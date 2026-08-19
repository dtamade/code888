program test_render;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.encoding,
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
  code888.tui.img,
  code888.tui.selection,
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

{ 最小 PNG 头（签名 + IHDR：宽 AWidth 高 AHeight）}
function PngHeader(AWidth, AHeight: Integer): TBytes;
begin
  SetLength(Result, 24);
  Result[0] := $89; Result[1] := $50; Result[2] := $4E; Result[3] := $47;
  Result[4] := $0D; Result[5] := $0A; Result[6] := $1A; Result[7] := $0A;
  Result[8] := 0; Result[9] := 0; Result[10] := 0; Result[11] := 13;
  Result[12] := Ord('I'); Result[13] := Ord('H'); Result[14] := Ord('D');
  Result[15] := Ord('R');
  Result[16] := (AWidth shr 24) and $FF; Result[17] := (AWidth shr 16) and $FF;
  Result[18] := (AWidth shr 8) and $FF; Result[19] := AWidth and $FF;
  Result[20] := (AHeight shr 24) and $FF; Result[21] := (AHeight shr 16) and $FF;
  Result[22] := (AHeight shr 8) and $FF; Result[23] := AHeight and $FF;
end;

{ 刀 23：图片消息 → 模型（mrUser + pkImage 单 part） }
function MakeImageModel(const ARef: string): TScrollbackModel;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
begin
  Snap := Default(TSessionSnapshot);
  SetLength(Snap.Messages, 1);
  Snap.Messages[0].Id := 'm1';
  Snap.Messages[0].Role := mrUser;
  SetLength(Snap.Messages[0].Parts, 1);
  Snap.Messages[0].Parts[0].Kind := pkImage;
  Snap.Messages[0].Parts[0].ImageRef := ARef;
  M := TScrollbackModel.Create(Snap);
  M.SetWrapWidth(40);
  Result := M;
end;

function RowAsString(ABuf: TBuffer; AY: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to ABuf.Width - 1 do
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

{ 刀 23 图片块——降级渲染：非像素协议 → 首行元数据 + 其余占位空格；
  无图片放置 }
procedure TestImageRenderDegrade;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LURI: string;
  LRow: string;
  I: Integer;
begin
  LURI := 'data:image/png;base64,' + Base64Encode(PngHeader(1, 1));
  M := MakeImageModel(LURI);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 40), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.RenderSel(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 40, 0, False);
  LRow := RowAsString(B, 0);
  { fit(1×1) = 40×20：首行元数据，与 img 底座输出逐字等值
    （避免按字节截断多字节 '×'/emoji 的脆弱前缀断言） }
  CheckEqual(TuiImageMetaLine(M.BlockAt(0).Image.Meta.Mime,
    M.BlockAt(0).Image.Meta.Width, M.BlockAt(0).Image.Meta.Height,
    M.BlockAt(0).Image.Meta.ByteLen), TrimRight(LRow),
    'degrade first row is meta line: "' + LRow + '"');
  for I := 1 to 19 do
    CheckEqual(StringOfChar(' ', 40), RowAsString(B, I), 'degrade placeholder rows');
  CheckEqual(0, B.ImagePlacementCount, '降级模式无图像放置');
  R.Free;
  B.Free;
  M.Free;
end;

{ 刀 23 图片块——像素渲染：占位行全空格 + 完全可见块放置
  PlaceImageEncoded（哈希/编码标记/居中区域）}
procedure TestImageRenderPixels;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LURI: string;
  P: TImagePlacement;
  I: Integer;
begin
  LURI := 'data:image/png;base64,' + Base64Encode(PngHeader(1, 1));
  M := MakeImageModel(LURI);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 40), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.RenderSel(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 40, 0, True);
  for I := 0 to 19 do
    CheckEqual(StringOfChar(' ', 40), RowAsString(B, I), 'pixel placeholder rows');
  CheckEqual(1, B.ImagePlacementCount, '像素模式 1 个放置');
  P := B.ImagePlacementAt(0);
  CheckTrue(P.Encoded, 'encoded 直传标记');
  CheckEqual(M.BlockAt(0).Image.Meta.Hash, P.Hash, '哈希 = 指纹（slot 去重键）');
  CheckEqual(40, P.Area.Width, '放置宽 = FitCols');
  CheckEqual(20, P.Area.Height, '放置高 = FitRows');
  CheckEqual(0, P.Area.Top, '块顶 = 视口首行');
  CheckEqual(1, P.PixelWidth, '像素宽 1');
  CheckEqual(1, P.PixelHeight, '像素高 1');
  CheckEqual(24, P.DataLen, '数据长 24');
  R.Free;
  B.Free;
  M.Free;
end;

{ 刀 23 图片块——部分可见（滚动中）不放置：core 无 source-crop，
  等整块可见再重放 }
procedure TestImageRenderPartial;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LURI: string;
begin
  LURI := 'data:image/png;base64,' + Base64Encode(PngHeader(1, 1));
  M := MakeImageModel(LURI);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 40), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  { 视口只有 10 行 < FitRows 20：整块不可见 → 不放置 }
  R.RenderSel(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 10, 0, True);
  CheckEqual(0, B.ImagePlacementCount, '部分可见不放置');
  R.Free;
  B.Free;
  M.Free;
end;

{ 刀 24 mermaid 围栏 → 端到端渲染：投影 art 行写进 buffer（盒角 + 箭头） }
procedure TestMermaidRender;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LJoined: string;
  I: Integer;
begin
  M := MakeModel(
    '```mermaid'#10 +
    'graph TD'#10 +
    '  A --> B'#10 +
    '```');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.RenderSel(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), BH, 0, False);
  LJoined := '';
  for I := 0 to BH - 1 do
    LJoined := LJoined + RowAsString(B, I);
  CheckTrue(Pos('┌', LJoined) > 0, 'rendered box top');
  CheckTrue(Pos('▼', LJoined) > 0, 'rendered arrow');
  CheckTrue(Pos('│', LJoined) > 0, 'rendered box side');
  R.Free;
  B.Free;
  M.Free;
end;

{ 刀 39：affordance 行标签弱化——'◇ mermaid'（显示列 0..8）→ 主题 Dim
  （tkComment 色板 = Th.Dim）；gap + [Copy Source] → 块基础色（sbAgent =
  主题 Text）。锚 grok mermaid_content.rs 标签 gray_dim / media.rs
  paint_diagram_affordances：标签弱化，按钮保持权重。 }
procedure TestMermaidAffordDim;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LAffRow: Integer;
begin
  M := MakeModel(
    '```mermaid'#10 +
    'graph TD'#10 +
    '  A --> B'#10 +
    '```');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.RenderSel(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), BH, 0, False);
  { 默认 auto：8 art + 1 affordance → 末行是 affordance 行 }
  LAffRow := M.TotalRows - 1;
  CheckTrue(LAffRow = 8, 'affordance row index 8');
  CheckTrue(Pos('◇', RowAsString(B, LAffRow)) > 0, 'affordance glyph present');
  { 标签 '◇ mermaid' 显示列 0..8 → Dim（= SyntaxPalette[tkComment]）}
  CheckTrue(ColorEquals(B.CellAt(0, LAffRow)^.Fg, Th.Dim), 'label first dim');
  CheckTrue(ColorEquals(B.CellAt(8, LAffRow)^.Fg, Th.Dim), 'label last dim');
  CheckTrue(ColorEquals(B.CellAt(0, LAffRow)^.Fg,
    Th.SyntaxPalette[tkComment]), 'label = tkComment color');
  { gap（列 9..11）与按钮（列 12 起）→ 块基础色 Text }
  CheckTrue(ColorEquals(B.CellAt(9, LAffRow)^.Fg, Th.Text), 'gap base');
  CheckTrue(ColorEquals(B.CellAt(12, LAffRow)^.Fg, Th.Text), 'button base');
  CheckTrue(ColorEquals(B.CellAt(19, LAffRow)^.Fg, Th.Text), 'button tail base');
  { art 行不受影响（无令牌 → 基础色）}
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.Text), 'art row base');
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
  T.Test('image degrade (K23)', @TestImageRenderDegrade);
  T.Test('image pixels (K23)', @TestImageRenderPixels);
  T.Test('image partial (K23)', @TestImageRenderPartial);
  T.Test('mermaid render (K24)', @TestMermaidRender);
  T.Test('mermaid afford dim (K39)', @TestMermaidAffordDim);

  if not T.Run then
    Halt(1);
end.
