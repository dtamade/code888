program test_render;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  nextpas.core.text.conv,
  nextpas.core.tui.ansi.parse,
  code888.protocol,
  code888.session,
  code888.tui.theme,
  code888.tui.scrollback,
  code888.tui.render,
  code888.tui.syntax;

var
  T: TTestSuite;

const
  BW = 20;
  BH = 40;

function MakeModel(AText: string): TScrollbackModel;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 1);
  Snap.Messages[0].Id := 'm1';
  Snap.Messages[0].Role := mrAssistant;
  SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkText;
  Snap.Messages[0].Parts[0].Text := AText;
  M := TScrollbackModel.Create(Snap);
  M.SetWrapWidth(BW);
  Result := M;
end;

function RowAsString(ABuf: TBuffer; AY: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to BW - 1 do
    Result := Result + CellGlyphAsString(ABuf.CellAt(I, AY)^);
end;

{ 首帧：全部视口行写入 buffer }
procedure TestFirstFrame;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LText: string;
  I: Integer;
begin
  LText := '';
  for I := 1 to 100 do
    LText := LText + 'line ' + IntToStr(I) + #10;
  M := MakeModel(LText);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  B.DirtyRows := 0;
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  CheckTrue(B.DirtyRows <> 0, 'first frame writes rows');
  CheckEqual('line 1', TrimRight(Copy(RowAsString(B, 0), 1, 6)), 'first row text');
  CheckEqual('line 40', TrimRight(Copy(RowAsString(B, 39), 1, 7)), 'row 40 text');
  R.Free;
  B.Free;
  M.Free;
end;

{ 流式稳定前缀：追加 1 行后重渲染，前缀行零重写（仅末行 dirty） }
procedure TestStreamPrefixStable;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  L: array of TAnsiLine;
begin
  M := MakeModel('first'#10'second'#10'third');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  B.DirtyRows := 0;
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  B.DirtyRows := 0;
  { 流式追加 1 行（同消息，进同一块） }
  SetLength(L, 1);
  L[0].Chars := 'fourth';
  M.AppendLines('m1', L);
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  CheckTrue(B.DirtyRows = (QWord(1) shl 3), 'only last row rewritten (bit3)');
  CheckEqual('fourth', TrimRight(RowAsString(B, 3)), 'appended row visible');
  R.Free;
  B.Free;
  M.Free;
end;

{ 滚动（ARow0 变化）：视口整体换内容 → 全量重写 }
procedure TestScrollFullRewrite;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LText: string;
  I: Integer;
begin
  LText := '';
  for I := 1 to 100 do
    LText := LText + 'row ' + IntToStr(I) + #10;
  M := MakeModel(LText);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  B.DirtyRows := 0;
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  B.DirtyRows := 0;
  R.Render(M, 10, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  CheckTrue(B.DirtyRows = (QWord(1) shl 40) - 1, 'scroll rewrites full viewport');
  R.Free;
  B.Free;
  M.Free;
end;

{ 样式：块 Kind → 主题样式（error 用 Err 色） }
procedure TestBlockStyles;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LMsg: TMessage;
  LStyle: TStyle;
  LCell: TCell;
begin
  Snap := Default(TSessionSnapshot);
  LMsg := Default(TMessage);
  LMsg.Id := 'e1';
  LMsg.Role := mrTool;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkToolResult;
  LMsg.Parts[0].ToolResult.Id := 't1';
  LMsg.Parts[0].ToolResult.Ok := False;
  LMsg.Parts[0].ToolResult.Error := 'E-001 boom';
  SetLength(Snap.Messages, 1);
  Snap.Messages[0] := LMsg;
  M := TScrollbackModel.Create(Snap);
  M.SetWrapWidth(BW);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  B.DirtyRows := 0;
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  LCell := B.CellAt(0, 0)^;
  LStyle := StyleFg(Th.Err);
  CheckTrue(ColorEquals(LCell.Fg, LStyle.Fg), 'error block uses err color');
  R.Free;
  B.Free;
  M.Free;
end;

{ 行特征样式：diff 块 + 行加工按 Hint 染色（VIEWS.md §2.2） }
procedure TestHintStyles;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LMsg: TMessage;
begin
  Snap := Default(TSessionSnapshot);
  LMsg := Default(TMessage);
  LMsg.Id := 'd1';
  LMsg.Role := mrTool;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkToolResult;
  LMsg.Parts[0].ToolResult.Id := 't1';
  LMsg.Parts[0].ToolResult.Ok := True;
  LMsg.Parts[0].ToolResult.Text := '--- a/f'#10'+++ b/f'#10'@@ -1 +1 @@'#10'-old'#10'+new';
  SetLength(Snap.Messages, 1);
  Snap.Messages[0] := LMsg;
  M := TScrollbackModel.Create(Snap);
  M.SetWrapWidth(BW);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  { 行 3 = '-old'（行 0: --- / 1: +++ / 2: @@ / 3: -old / 4: +new） }
  CheckTrue(ColorEquals(B.CellAt(0, 3)^.Fg, Th.Err), 'minus line err color');
  CheckTrue(ColorEquals(B.CellAt(0, 4)^.Fg, Th.Ok), 'plus line ok color');
  CheckTrue(ColorEquals(B.CellAt(0, 2)^.Fg, Th.Info), 'hunk line info color');
  R.Free;
  B.Free;
  M.Free;
end;

{ wrap 变窄：行内容重排 → 变化行重写 }
procedure TestWrapResizeRewrite;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LText: string;
  I: Integer;
begin
  LText := '';
  for I := 1 to 5 do
    LText := LText + 'abcdefghijklmnopqrstuvwxyzabcdefghijklmnopqrstuvwxyz'#10;
  M := MakeModel(LText);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  B.DirtyRows := 0;
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  B.DirtyRows := 0;
  M.SetWrapWidth(10);
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  CheckTrue(B.DirtyRows <> 0, 'wrap change rewrites affected rows');
  R.Free;
  B.Free;
  M.Free;
end;

{ S17b 语法高亮：围栏块内行 token 分色（关键字用 SyntaxPalette） }
procedure TestSyntaxColoring;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  F: TScrollbackFoldOptions;
begin
  M := MakeModel('```bash'#10'if true; then echo hi; fi'#10'```');
  M.SetWrapWidth(BW);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  F := Default(TScrollbackFoldOptions);
  R.Render(M, 0, B, DefaultRenderTheme(Th), F);
  { 第 2 行（围栏内）：'if' 关键字 → SyntaxPalette[tkKeyword] }
  CheckTrue(ColorEquals(B.CellAt(0, 1)^.Fg, Th.SyntaxPalette[tkKeyword]),
    'keyword colored');
  { 'echo' 非关键字 → 基础样式（agent text 色） }
  CheckTrue(ColorEquals(B.CellAt(8, 1)^.Fg, Th.Text),
    'plain word uses base style');
  { 第 1 行（```bash 围栏标记）不 tokenize }
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.Text),
    'fence marker plain');
  R.Free;
  B.Free;
  M.Free;
end;

{ 空模型：渲染不写任何行、不崩 }
procedure TestEmptyModel;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
begin
  M := TScrollbackModel.Create(Default(TSessionSnapshot));
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  B.DirtyRows := 0;
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  CheckTrue(B.DirtyRows = 0, 'empty model writes nothing');
  R.Free;
  B.Free;
  M.Free;
end;

begin
  T := TTestSuite.Create('code888 tui render (M13 S5)');
  T.Test('first frame (M13 S5)', @TestFirstFrame);
  T.Test('stream prefix stable (M13 S5)', @TestStreamPrefixStable);
  T.Test('scroll full rewrite (M13 S5)', @TestScrollFullRewrite);
  T.Test('block styles (M13 S5)', @TestBlockStyles);
  T.Test('hint styles (M13 S14b)', @TestHintStyles);
  T.Test('wrap resize rewrite (M13 S5)', @TestWrapResizeRewrite);
  T.Test('empty model (M13 S5)', @TestEmptyModel);

  if not T.Run then
    Halt(1);
end.
