program test_render;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.checksum.fnv64,
  nextpas.core.encoding,
  nextpas.core.tui.base,
  nextpas.core.tui.buffer,
  nextpas.core.tui.cell,
  nextpas.core.tui.color,
  nextpas.core.tui.style,
  nextpas.core.text.conv,
  nextpas.core.tui.ansi.parse,
  nextpas.core.image.png,
  code888.protocol,
  code888.session,
  code888.tui.theme,
  code888.tui.scrollback.model,
  code888.tui.scrollback.types,
  code888.tui.render,
  code888.tui.render.row,
  code888.tui.img,
  code888.tui.selection,
  code888.tui.syntax,
  tuitest.pngheader,
  tuitest.rowasstring;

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
  { D5：无配对 → 通用摘要首行（行 0），diff 行顺延 +1 }
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg,
    DefaultRenderTheme(Th).ToolResult.Fg), 'summary dim color');
  { 行 4 = '-old'（行 1: --- / 2: +++ / 3: @@ / 4: -old / 5: +new） }
  CheckTrue(ColorEquals(B.CellAt(0, 4)^.Fg, Th.Err), 'minus line err color');
  CheckTrue(ColorEquals(B.CellAt(0, 5)^.Fg, Th.Ok), 'plus line ok color');
  CheckTrue(ColorEquals(B.CellAt(0, 3)^.Fg, Th.Info), 'hunk line info color');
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
  { 第 2 行（围栏内）：'if' 关键字 → SyntaxPalette[tkKeyword].Fg }
  CheckTrue(ColorEquals(B.CellAt(0, 1)^.Fg, Th.SyntaxPalette[tkKeyword].Fg),
    'keyword colored');
  { 'echo' 非关键字 → 基础样式（agent text 色） }
  CheckTrue(ColorEquals(B.CellAt(8, 1)^.Fg, Th.Text),
    'plain word uses base style');
  { E3-T8：围栏行语言名可见化——标记 '```' 操作符色，语言 'bash' 类型色，
    围栏行底轻 tint（Line）；检测仍是 DetectFenceLanguage 单源。 }
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.SyntaxPalette[tkOperator].Fg),
    'fence marker operator colored');
  CheckTrue(ColorEquals(B.CellAt(3, 0)^.Fg, Th.SyntaxPalette[tkType].Fg),
    'fence language name type colored');
  CheckTrue(ColorEquals(B.CellAt(3, 0)^.Bg, Th.Line),
    'fence row light tint');
  R.Free;
  B.Free;
  M.Free;
end;

{ t13h：滚进代码块中段，围栏行已在视口之上 —— 语法高亮必须还在。
  回归锁的是**真实渲染**：改前每帧 `LInFence := False` 从视口首行起扫，
  ARow0=1 时开围栏那行在视口之外 ⇒ 整段判「不在围栏内」⇒ 关键字不着色，
  代码块看起来就是一片正文（用户会以为高亮坏了，而不是「滚一下就没了」）。 }
procedure TestSyntaxColoringScrolledIntoFence;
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
  { ARow0 = 1：视口首行就是代码行，'```bash' 在视口之上 }
  R.Render(M, 1, B, DefaultRenderTheme(Th), F);
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.SyntaxPalette[tkKeyword].Fg),
    'keyword still colored when viewport starts inside the fence');
  CheckTrue(ColorEquals(B.CellAt(8, 0)^.Fg, Th.Text),
    'plain word still base style when scrolled into the fence');
  { 缓存路径：ClearCache 后重渲，SeedFence 重算，结果必须一致 }
  R.ClearCache;
  R.Render(M, 1, B, DefaultRenderTheme(Th), F);
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.SyntaxPalette[tkKeyword].Fg),
    'keyword colored again after cache clear (seed recomputed)');
  { 回到块首：围栏行按 E3-T8 着色（操作符标记 + 类型色语言名 + 轻 tint）}
  R.ClearCache;
  R.Render(M, 0, B, DefaultRenderTheme(Th), F);
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.SyntaxPalette[tkOperator].Fg),
    'fence marker line operator colored at block top');
  CheckTrue(ColorEquals(B.CellAt(3, 0)^.Fg, Th.SyntaxPalette[tkType].Fg),
    'fence language name type colored at block top');
  CheckTrue(ColorEquals(B.CellAt(0, 1)^.Fg, Th.SyntaxPalette[tkKeyword].Fg),
    'keyword still colored at block top (no regression)');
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
  LURI := 'data:image/png;base64,' + Base64Encode(TestPngHeader(1, 1));
  M := MakeImageModel(LURI);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 40), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.Render(M, 0, B, DefaultRenderTheme(Th),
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
  R.Free;
  B.Free;
  M.Free;
end;

{ 刀 23 图片块——像素模式回退：core Buffer.PlaceImageEncoded 已迁出
  （ex-buffer 纯 cell 化，kitty 原生直传待 P5 回接）→ 像素模式同样走
  半块 ▀ 真彩直写；占位行全空格（替代元数据降级） }
procedure TestImageRenderPixels;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LURI: string;
  LPix, LPng: TBytes;
  LExp: string;
  I: Integer;
const
  HalfGlyph = #$E2#$96#$80;
begin
  SetLength(LPix, 16);
  LPix[0] := 255; LPix[1] := 0; LPix[2] := 0; LPix[3] := 255;
  LPix[4] := 0; LPix[5] := 255; LPix[6] := 0; LPix[7] := 255;
  LPix[8] := 0; LPix[9] := 0; LPix[10] := 255; LPix[11] := 255;
  LPix[12] := 255; LPix[13] := 255; LPix[14] := 0; LPix[15] := 255;
  LPng := PngEncodeRgba(LPix, 2, 2);
  LURI := 'data:image/png;base64,' + Base64Encode(LPng);
  M := MakeImageModel(LURI);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 40), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 40, 0, True);
  LExp := '';
  for I := 1 to 40 do
    LExp := LExp + HalfGlyph;
  for I := 0 to 19 do
    CheckEqual(LExp, RowAsString(B, I), 'pixel fallback halfblock row');
  CheckEqual(StringOfChar(' ', 40), RowAsString(B, 20),
    'pixel fallback ends at fitrows');
  R.Free;
  B.Free;
  M.Free;
end;

{ 刀 23 部分可见语义 + 刀 60 行带：部分可见（滚动中）→ 只画可见行带的
  ▀ 子矩阵（顶未裁、下端裁），视口外行保持空白；像素模式同口径 }
procedure TestImageRenderPartial;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LURI: string;
  LPix, LPng: TBytes;
  LExp: string;
  I: Integer;
const
  HalfGlyph = #$E2#$96#$80;
begin
  SetLength(LPix, 16);
  LPix[0] := 255; LPix[1] := 0; LPix[2] := 0; LPix[3] := 255;
  LPix[4] := 0; LPix[5] := 255; LPix[6] := 0; LPix[7] := 255;
  LPix[8] := 0; LPix[9] := 0; LPix[10] := 255; LPix[11] := 255;
  LPix[12] := 255; LPix[13] := 255; LPix[14] := 0; LPix[15] := 255;
  LPng := PngEncodeRgba(LPix, 2, 2);
  LURI := 'data:image/png;base64,' + Base64Encode(LPng);
  M := MakeImageModel(LURI);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 40), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  { 视口只有 10 行 < FitRows 20：可见带 = 块顶部 10 行 ▀，其后空白 }
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 10, 0, True);
  LExp := '';
  for I := 1 to 40 do
    LExp := LExp + HalfGlyph;
  for I := 0 to 9 do
    CheckEqual(LExp, RowAsString(B, I), 'partial visible row');
  for I := 10 to 11 do
    CheckEqual(StringOfChar(' ', 40), RowAsString(B, I),
      'partial outside viewport blank');
  R.Free;
  B.Free;
  M.Free;
end;

{ 刀 60 source-crop——上端裁：块滚出视口顶后，源带从块中部开始；
  SrcY > 0 且 Area 贴视口顶 }
procedure TestImageRenderCropTop;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LURI: string;
  LPix, LPng: TBytes;
  LExp: string;
  LFitRows, I: Integer;
const
  HalfGlyph = #$E2#$96#$80;
begin
  SetLength(LPix, 16);
  LPix[0] := 255; LPix[1] := 0; LPix[2] := 0; LPix[3] := 255;
  LPix[4] := 0; LPix[5] := 255; LPix[6] := 0; LPix[7] := 255;
  LPix[8] := 0; LPix[9] := 0; LPix[10] := 255; LPix[11] := 255;
  LPix[12] := 255; LPix[13] := 255; LPix[14] := 0; LPix[15] := 255;
  LPng := PngEncodeRgba(LPix, 2, 2);
  LURI := 'data:image/png;base64,' + Base64Encode(LPng);
  M := MakeImageModel(LURI);
  LFitRows := M.BlockAt(0).Image.FitRows;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 40), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  { 滚过半图：块上部行在视口外 → 可见带为块中部 10 行 ▀，贴视口顶 }
  R.Render(M, LFitRows div 2, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 10, 0, True);
  LExp := '';
  for I := 1 to 40 do
    LExp := LExp + HalfGlyph;
  for I := 0 to 9 do
    CheckEqual(LExp, RowAsString(B, I), 'croptop visible band row');
  R.Free;
  B.Free;
  M.Free;
end;

{ 刀 55 半块像素渲染：ipHalfBlock 协议（AImagePixels=False）时真彩 ▀
  色块直写 buffer——解码成功 → 占位行全空格（替代元数据降级）、
  无 kitty 放置、cell glyph/fg/bg 精确、行脏标记已置 }
procedure TestImageRenderHalfBlock;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LURI: string;
  LPix, LPng: TBytes;
  LCell: PCell;
  LExp: string;
  I: Integer;
const
  { ▀ U+2580 的 UTF-8 三字节（string=AnsiString，避免 StringOfChar
    WideChar 重载） }
  HalfGlyph = #$E2#$96#$80;
begin
  { 真 PNG：2×2 四色（上红 绿 / 下蓝 黄）→ fit = 40×20 cells }
  SetLength(LPix, 16);
  LPix[0] := 255; LPix[1] := 0; LPix[2] := 0; LPix[3] := 255;
  LPix[4] := 0; LPix[5] := 255; LPix[6] := 0; LPix[7] := 255;
  LPix[8] := 0; LPix[9] := 0; LPix[10] := 255; LPix[11] := 255;
  LPix[12] := 255; LPix[13] := 255; LPix[14] := 0; LPix[15] := 255;
  LPng := PngEncodeRgba(LPix, 2, 2);
  LURI := 'data:image/png;base64,' + Base64Encode(LPng);
  M := MakeImageModel(LURI);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 40), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 40, 0, False);
  { 半块像素直写：FitRows=20 行全为 ▀ 色块字符（色值断言见下方逐 cell；
    占位空格被循环末 cell 覆盖 = 预期行为），第 21 行起恢复空白 }
  LExp := '';
  for I := 1 to 40 do
    LExp := LExp + HalfGlyph;
  for I := 0 to 19 do
    CheckEqual(LExp, RowAsString(B, I), 'halfblock pixel row');
  CheckEqual(StringOfChar(' ', 40), RowAsString(B, 20),
    'halfblock ends at fitrows');
  { 左列 cell：▀ fg=红 bg=红（PH=40 ≫ LH=2 放大场景相邻像素行同源；
    fg≠bg 的缩小采样由 test_img 半块矩阵用例覆盖） }
  LCell := B.CellAt(0, 0);
  CheckTrue(LCell <> nil, 'cell0 存在');
  if LCell <> nil then
  begin
    CheckTrue(CellGlyphAsString(LCell^) = HalfGlyph, 'glyph 上半块');
    CheckEqual(Integer(ckRgb), Integer(LCell^.Fg.Kind), 'fg kind rgb');
    CheckEqual(Integer(255), Integer(LCell^.Fg.R), 'fg r 红');
    CheckEqual(Integer(0), Integer(LCell^.Fg.G), 'fg g');
    CheckEqual(Integer(255), Integer(LCell^.Bg.R), 'bg r 红');
    CheckEqual(Integer(0), Integer(LCell^.Bg.B), 'bg b');
  end;
  { 右列 cell39：SX=1 → 上绿下绿（最近邻不串列） }
  LCell := B.CellAt(39, 0);
  CheckTrue(LCell <> nil, 'cell39 存在');
  if LCell <> nil then
  begin
    CheckEqual(Integer(0), Integer(LCell^.Fg.R), 'c39 fg r 绿');
    CheckEqual(Integer(255), Integer(LCell^.Fg.G), 'c39 fg g 绿');
    CheckEqual(Integer(0), Integer(LCell^.Bg.R), 'c39 bg r 绿');
    CheckEqual(Integer(0), Integer(LCell^.Bg.B), 'c39 bg b 绿');
  end;
  { 直写后行脏标记（core DiffInto 未脏行跳过 → 不标脏即丢帧）。
    用缓存命中帧隔离：同 renderer 二次渲染，全部行 LSame 命中
    （无 SetString → 无行写入脏位）→ 脏位只可能来自半块 cell 直写 }
  B.DirtyRows := 0;
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 40, 0, False);
  CheckTrue((B.DirtyRows and QWord(1)) <> 0,
    'row0 dirty on cache-hit frame (halfblock direct write)');
  R.Free;
  B.Free;
  M.Free;
end;

{ 刀 60 source-crop——半块部分可见：只画可见行带的 ▀ 子矩阵
  （Band0 源行偏移），视口外行保持空白；无 kitty 放置 }
procedure TestImageRenderHalfBand;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LURI: string;
  LPix, LPng: TBytes;
  LExp: string;
  I: Integer;
const
  HalfGlyph = #$E2#$96#$80;
begin
  SetLength(LPix, 16);
  LPix[0] := 255; LPix[1] := 0; LPix[2] := 0; LPix[3] := 255;
  LPix[4] := 0; LPix[5] := 255; LPix[6] := 0; LPix[7] := 255;
  LPix[8] := 0; LPix[9] := 0; LPix[10] := 255; LPix[11] := 255;
  LPix[12] := 255; LPix[13] := 255; LPix[14] := 0; LPix[15] := 255;
  LPng := PngEncodeRgba(LPix, 2, 2);
  LURI := 'data:image/png;base64,' + Base64Encode(LPng);
  M := MakeImageModel(LURI);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 40), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  { 视口 10 行 < FitRows 20：可见带 = 块顶部 10 行 ▀，其后空白 }
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 10, 0, False);
  LExp := '';
  for I := 1 to 40 do
    LExp := LExp + HalfGlyph;
  for I := 0 to 9 do
    CheckEqual(LExp, RowAsString(B, I), 'halfband visible row');
  for I := 10 to 11 do
    CheckEqual(StringOfChar(' ', 40), RowAsString(B, I),
      'halfband outside viewport blank');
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
  R.Render(M, 0, B, DefaultRenderTheme(Th),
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
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), BH, 0, False);
  { 默认 auto：8 art + 1 affordance → 末行是 affordance 行 }
  LAffRow := M.TotalRows - 1;
  CheckTrue(LAffRow = 8, 'affordance row index 8');
  CheckTrue(Pos('◇', RowAsString(B, LAffRow)) > 0, 'affordance glyph present');
  { 标签 '◇ mermaid' 显示列 0..8 → Dim（= SyntaxPalette[tkComment].Fg）}
  CheckTrue(ColorEquals(B.CellAt(0, LAffRow)^.Fg, Th.Dim), 'label first dim');
  CheckTrue(ColorEquals(B.CellAt(8, LAffRow)^.Fg, Th.Dim), 'label last dim');
  CheckTrue(ColorEquals(B.CellAt(0, LAffRow)^.Fg,
    Th.SyntaxPalette[tkComment].Fg), 'label = tkComment color');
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

{ D2 固件：双根（u1/a1/u2/a2 各 1 行文本块 0..3） }
function MakeTwoRootModel: TScrollbackModel;
var
  Snap: TSessionSnapshot;
  M: TScrollbackModel;
  procedure AppendMsg(const AId: string; ARole: TMessageRole; const AText: string);
  var
    LMsg: TMessage;
  begin
    LMsg := Default(TMessage);
    LMsg.Id := AId;
    LMsg.Role := ARole;
    SetLength(LMsg.Parts, 1);
    LMsg.Parts[0].Kind := pkText;
    LMsg.Parts[0].Text := AText;
    SetLength(Snap.Messages, System.Length(Snap.Messages) + 1);
    Snap.Messages[System.High(Snap.Messages)] := LMsg;
  end;
begin
  Snap := Default(TSessionSnapshot);
  AppendMsg('u1', mrUser, 'first');
  AppendMsg('a1', mrAssistant, 'reply one');
  AppendMsg('u2', mrUser, 'second');
  AppendMsg('a2', mrAssistant, 'reply two');
  M := TScrollbackModel.Create(Snap);
  M.SetWrapWidth(BW);
  Result := M;
end;

procedure FillTwoSpans(var F: TScrollbackFoldOptions; ASecond: TReqSpanState);
begin
  F := Default(TScrollbackFoldOptions);
  SetLength(F.TreeSpans, 2);
  F.TreeSpans[0].BlockFrom := 0;
  F.TreeSpans[0].BlockTo := 1;
  F.TreeSpans[0].Summary := '❯ first';
  F.TreeSpans[0].Collapsed := False;
  F.TreeSpans[0].State := rsDone;
  F.TreeSpans[1].BlockFrom := 2;
  F.TreeSpans[1].BlockTo := 3;
  F.TreeSpans[1].Summary := '❯ second';
  F.TreeSpans[1].Collapsed := False;
  F.TreeSpans[1].State := ASecond;
end;

{ D2：旧窗边框弱化（Soft），末窗恒亮；失败窗恒亮（D6） }
procedure TestChromeDimOldWindow;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  F: TScrollbackFoldOptions;
  LDim, LBright: TColor;
begin
  M := MakeTwoRootModel;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  LDim := DefaultRenderTheme(Th).ToolResult.Fg;
  LBright := DefaultRenderTheme(Th).User.Fg;
  R := TScrollbackRenderer.Create;
  { 两窗全放下：[top1, first, reply one, bottom1, top2, second, ...] }
  FillTwoSpans(F, rsDone);
  R.Render(M, 0, B, DefaultRenderTheme(Th), F);
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, LDim), 'old top dimmed');
  CheckTrue(ColorEquals(B.CellAt(0, 3)^.Fg, LDim), 'old bottom dimmed');
  CheckTrue(ColorEquals(B.CellAt(0, 4)^.Fg, LBright), 'latest top bright');
  CheckTrue(ColorEquals(B.CellAt(0, 7)^.Fg, LBright) or
    ColorEquals(B.CellAt(0, 7)^.Fg, Th.Text), 'latest bottom bright');
  { 旧窗失败 → 恒亮（字形 ✗ 已由 S46/D3 保证，此处只钉亮度） }
  FillTwoSpans(F, rsDone);
  F.TreeSpans[0].State := rsFailed;
  R.Render(M, 0, B, DefaultRenderTheme(Th), F);
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, LBright), 'failed top bright');
  CheckTrue(ColorEquals(B.CellAt(0, 3)^.Fg, LBright), 'failed bottom bright');
  R.Free;
  B.Free;
  M.Free;
end;

{ D2：跨帧末窗翻转（文本/kind/选区全同 → 弱化位仍触发重画） }
procedure TestChromeDimFlip;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  F: TScrollbackFoldOptions;
  LDim, LBright: TColor;
begin
  M := MakeTwoRootModel;
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  LDim := DefaultRenderTheme(Th).ToolResult.Fg;
  LBright := DefaultRenderTheme(Th).User.Fg;
  R := TScrollbackRenderer.Create;
  { 首帧单窗（span1 即末窗 → 亮） }
  F := Default(TScrollbackFoldOptions);
  SetLength(F.TreeSpans, 1);
  F.TreeSpans[0].BlockFrom := 0;
  F.TreeSpans[0].BlockTo := 1;
  F.TreeSpans[0].Summary := '❯ first';
  F.TreeSpans[0].Collapsed := False;
  F.TreeSpans[0].State := rsDone;
  R.Render(M, 0, B, DefaultRenderTheme(Th), F);
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, LBright), 'single window bright');
  { 次帧新根到达（同首行同文本 → 旧顶必须翻暗） }
  FillTwoSpans(F, rsDone);
  R.Render(M, 0, B, DefaultRenderTheme(Th), F);
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, LDim), 'old top flipped dim');
  R.Free;
  B.Free;
  M.Free;
end;

{ S46：滞留末帧映射——边框命中/上方扣减/世代失配/首行失配/未渲染/手动作废 }
procedure TestChromeMapViewRow;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  F: TScrollbackFoldOptions;
  LAdj, LChrome: Integer;
begin
  M := MakeModel('l1'#10'l2'#10'l3');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  { 未渲染 → 滞留无效，走旧路径 }
  CheckTrue(not R.MapViewRow(0, M.Generation, 0, LAdj, LChrome),
    'no frame not mapped');
  F := Default(TScrollbackFoldOptions);
  SetLength(F.TreeSpans, 1);
  F.TreeSpans[0].BlockFrom := 0;
  F.TreeSpans[0].BlockTo := 0;
  F.TreeSpans[0].Summary := '❯ t · 1 响应';
  F.TreeSpans[0].Collapsed := False;
  F.TreeSpans[0].State := rsDone;
  { 3 内容 + 顶 + 底 = 5 行（R1：5 ≤ 40 放得下） }
  R.Render(M, 0, B, DefaultRenderTheme(Th), F);
  CheckTrue(R.MapViewRow(0, M.Generation, 0, LAdj, LChrome),
    'top chrome mapped');
  CheckEqual(0, LChrome, 'top chrome block');
  CheckTrue(R.MapViewRow(1, M.Generation, 0, LAdj, LChrome),
    'content row mapped');
  CheckEqual(-1, LChrome, 'content not chrome');
  CheckEqual(0, LAdj, 'one chrome above subtracted');
  CheckTrue(R.MapViewRow(3, M.Generation, 0, LAdj, LChrome),
    'last content mapped');
  CheckEqual(2, LAdj, 'chrome above counted once');
  CheckTrue(R.MapViewRow(4, M.Generation, 0, LAdj, LChrome),
    'bottom chrome mapped');
  CheckEqual(0, LChrome, 'bottom chrome block');
  { 世代失配（全量重排后未重渲）→ 过期 }
  CheckTrue(not R.MapViewRow(1, M.Generation + 1, 0, LAdj, LChrome),
    'generation mismatch expired');
  { 首行失配（滚动后）→ 过期 }
  CheckTrue(not R.MapViewRow(1, M.Generation, 2, LAdj, LChrome),
    'row0 mismatch expired');
  { 越界 → 过期 }
  CheckTrue(not R.MapViewRow(40, M.Generation, 0, LAdj, LChrome),
    'out of frame expired');
  { fold 切换手动作废 → 过期（同帧点击不误映射） }
  R.InvalidateLastView;
  CheckTrue(not R.MapViewRow(0, M.Generation, 0, LAdj, LChrome),
    'invalidated not mapped');
  R.Free;
  B.Free;
  M.Free;
end;

{ 选区哈希 core 单源：空=偏移值（core 空输入语义）；确定性；区间/数量变化必重写 }
procedure TestSelRunsHash;
var
  A, B: array of TScrollbackSelRun;
begin
  SetLength(A, 0);
  CheckTrue(SelRunsHash(A) = QWord(FNV1A64_OFFSET), 'empty is core offset');
  SetLength(A, 2);
  A[0].ColFrom := 3; A[0].ColTo := 9;
  A[1].ColFrom := 0; A[1].ColTo := 20;
  CheckTrue(SelRunsHash(A) = SelRunsHash(A), 'deterministic');
  B := Copy(A, 0, Length(A));
  B[1].ColTo := 21;
  CheckTrue(SelRunsHash(A) <> SelRunsHash(B), 'col change rewrites');
  B := Copy(A, 0, Length(A));
  SetLength(B, 1);
  CheckTrue(SelRunsHash(A) <> SelRunsHash(B), 'count change rewrites');
end;

{ T2 C3：半块 LRU 原语——空表未命中/负块号未命中/存取命中/
  round-robin 逐出最旧（与 DoRender 共用同一条实现）。 }
procedure TestHalfLru;
var
  S: array of TTuiHalfSlot;
  N, I: Integer;
  Cells: TTuiHalfCells;
begin
  SetLength(S, 4);
  for I := 0 to High(S) do
    S[I].BlockIndex := -1;
  N := 0;
  Cells := nil;
  CheckEqual(-1, TuiHalfCacheFind(S, 3), 'empty miss');
  CheckEqual(-1, TuiHalfCacheFind(S, -1), 'negative block miss');
  TuiHalfCacheStore(S, N, 3, True, 40, 24, Cells);
  TuiHalfCacheStore(S, N, 5, False, 40, 24, Cells);
  CheckEqual(0, TuiHalfCacheFind(S, 3), 'stored hit slot0');
  CheckEqual(1, TuiHalfCacheFind(S, 5), 'stored hit slot1');
  CheckEqual(2, N, 'cursor advanced');
  TuiHalfCacheStore(S, N, 7, True, 40, 24, Cells);
  TuiHalfCacheStore(S, N, 9, True, 40, 24, Cells);
  TuiHalfCacheStore(S, N, 11, True, 40, 24, Cells);
  CheckEqual(-1, TuiHalfCacheFind(S, 3), 'oldest evicted');
  CheckEqual(0, TuiHalfCacheFind(S, 11), 'newest stored at slot0');
  CheckTrue(TuiHalfCacheFind(S, 5) >= 0, 'others kept');
  CheckTrue(TuiHalfCacheFind(S, 7) >= 0, 'others kept');
  CheckTrue(TuiHalfCacheFind(S, 9) >= 0, 'others kept');
end;

{ T2 C5：反色单源——render.row 实现交换前景/背景 }
procedure TestInvertSingleSource;
var
  A, B: TStyle;
begin
  A := Default(TStyle);
  A.Fg := RgbColor(10, 20, 30);
  A.Bg := RgbColor(200, 210, 220);
  B := RenderRowInvertStyle(A);
  CheckTrue(ColorEquals(B.Fg, A.Bg), 'invert fg takes bg');
  CheckTrue(ColorEquals(B.Bg, A.Fg), 'invert bg takes fg');
end;

{ R27 + T2.7-A：tab 显示单源——render.row 把 #9 展开到下一制表位
  （TabWidth - (col mod TabWidth) 列，默认 4）；列映射与
  selection.RowDisplayCol 同口径；含 tab 段选区反色覆盖整段；文本保原始
  #9 字节（展开只发生在 cell 写入）。 }
procedure TestTabDisplaySingleSource;
var
  B: TBuffer;
  V: TScrollbackViewLine;
  Cols: TColMapArray;
  A: TStyle;
  Syn: array of TTuiSyntaxStyle;
  LText: AnsiString;
begin
  LText := 'a'#9'b';
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, 2), CELL_EMPTY);
  A := Default(TStyle);
  Syn := nil;
  V := Default(TScrollbackViewLine);
  V.Text := LText;
  Cols := nil;
  RenderRow(B, 0, V, A, Syn, Cols);
  CheckEqual('a', CellGlyphAsString(B.CellAt(0, 0)^), 'col0 = a');
  CheckEqual(' ', CellGlyphAsString(B.CellAt(1, 0)^), 'tab col1 = space');
  CheckEqual(' ', CellGlyphAsString(B.CellAt(3, 0)^), 'tab last col = space');
  CheckEqual('b', CellGlyphAsString(B.CellAt(4, 0)^), 'col4 = b (tab stop)');
  CheckEqual(1, Cols[1], 'byte1 -> col1 (tab start)');
  CheckEqual(4, Cols[2], 'byte2 -> col4');
  CheckEqual(5, Cols[3], 'end -> col5');
  CheckEqual(4, RowDisplayCol(LText, 2), 'map agrees with RowDisplayCol');
  CheckEqual(5, RowDisplayCol(LText, 3), 'end agrees');
  { 选区 (1,4) 即整 tab（列 1..3）→ 反色；列 4 的 b 正常 }
  SetLength(V.SelRuns, 1);
  V.SelRuns[0].ColFrom := 1;
  V.SelRuns[0].ColTo := 4;
  A.Fg := RgbColor(1, 2, 3);
  A.Bg := RgbColor(4, 5, 6);
  RenderRow(B, 1, V, A, Syn, Cols);
  CheckTrue(ColorEquals(B.CellAt(1, 1)^.Bg, A.Fg), 'tab run inverted col1');
  CheckTrue(ColorEquals(B.CellAt(3, 1)^.Bg, A.Fg), 'tab run inverted col3');
  CheckTrue(ColorEquals(B.CellAt(4, 1)^.Bg, A.Bg), 'col4 outside run');
  CheckEqual('b', CellGlyphAsString(B.CellAt(4, 1)^), 'b intact after run');
  B.Free;
end;

{ E3-T3 F29 夹具：手工 token（渲染边界吸附用例直驱 RenderRow；kind 直接给
  枚举，绕过 tokenizer 的字节分类——用来构造 tokenizer 边界落字素内部的情形）。 }
function MakeTok(AFrom, ALen: Integer; AKind: TTuiTokenKind): TTuiToken;
begin
  Result.ByteFrom := AFrom;
  Result.ByteLen := ALen;
  Result.Kind := AKind;
end;

{ E3-T3 F29（先测后判）：tokenizer 逐字节分类 ⇒ token 边界可落字素内部
  （CJK 字节串整体归文本故其内部切分只在手工 token 出现；ASCII 基字 +
  组合符/VS16/ZWJ 续段是 tokenizer 的真实产出，见下条用例）。渲染侧 SnapUp
  （render.row 单点）把 token 段起点/终点吸附到字素边界：字素只被一次
  WriteSeg 写完、按**首字节所属 token** 着色，内部切段 token 收缩为空。
  逐 cell 断言 glyph 原始字节 / Width / Skip / Fg —— 吸附前这里是
  「写半个 UTF-8 序列 + 尾字节丢弃」（半 CJK 只剩首字节乱码 cell、组合符
  被宽 0 吞掉）。 }
procedure TestGraphemeSnapMidToken;
var
  B: TBuffer;
  V: TScrollbackViewLine;
  Cols: TColMapArray;
  A: TStyle;
  Syn: array of TTuiSyntaxStyle;
  Tk: TTuiTokenArray;
  LAccent: AnsiString;
begin
  A := Default(TStyle);
  A.Fg := RgbColor(1, 2, 3);
  A.Bg := RgbColor(4, 5, 6);
  SetLength(Syn, 9);
  Syn[Ord(tkKeyword)].Fg := RgbColor(20, 20, 20);
  Syn[Ord(tkString)].Fg := RgbColor(30, 30, 30);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, 2), CELL_EMPTY);
  Cols := nil;

  { 场景 1：'中' 手工切 [0,1)kw + [1,3)str —— 边界落 3 字节字内部。
    吸附后 kw 段终点 = 字素末（字节 3），整字素一次写入。 }
  SetLength(Tk, 2);
  Tk[0] := MakeTok(0, 1, tkKeyword);
  Tk[1] := MakeTok(1, 2, tkString);
  V := Default(TScrollbackViewLine);
  V.Text := '中';
  V.Tokens := Tk;
  RenderRow(B, 0, V, A, Syn, Cols);
  CheckEqual('中', CellGlyphAsString(B.CellAt(0, 0)^),
    'cjk glyph whole (no half utf8)');
  CheckEqual(2, Integer(B.CellAt(0, 0)^.Width), 'cjk width 2');
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Syn[Ord(tkKeyword)].Fg),
    'base-byte token owns the cluster');
  CheckTrue(B.CellAt(1, 0)^.Skip, 'col1 continuation skip');
  CheckEqual(0, Integer(B.CellAt(1, 0)^.Width), 'continuation width 0');
  CheckEqual(' ', CellGlyphAsString(B.CellAt(2, 0)^), 'no write beyond cluster');
  CheckEqual(2, Cols[1], 'map byte1 -> end col');
  CheckEqual(2, Cols[2], 'map byte2 -> end col');
  CheckEqual(2, Cols[3], 'map end -> end col');

  { 场景 2：只有落在字素内部的段（[1,3)）——半个字素不着色，整行基色 }
  SetLength(Tk, 1);
  Tk[0] := MakeTok(1, 2, tkString);
  V.Tokens := Tk;
  RenderRow(B, 1, V, A, Syn, Cols);
  CheckEqual('中', CellGlyphAsString(B.CellAt(0, 1)^),
    'inside-only token leaves cluster to base');
  CheckTrue(ColorEquals(B.CellAt(0, 1)^.Fg, A.Fg),
    'cluster keeps base color (token collapsed)');

  { 场景 3：组合符（宽 0 续段）手工切 [0,1)kw + [1,3)txt }
  LAccent := 'e' + #$CC#$81;                 { e + U+0301 }
  SetLength(Tk, 2);
  Tk[0] := MakeTok(0, 1, tkKeyword);
  Tk[1] := MakeTok(1, 2, tkText);
  V := Default(TScrollbackViewLine);
  V.Text := LAccent;
  V.Tokens := Tk;
  RenderRow(B, 0, V, A, Syn, Cols);
  CheckEqual(LAccent, CellGlyphAsString(B.CellAt(0, 0)^),
    'combining mark kept in one cell');
  CheckEqual(1, Integer(B.CellAt(0, 0)^.Width), 'cluster width 1');
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Syn[Ord(tkKeyword)].Fg),
    'cluster takes base-byte token color');
  CheckEqual(1, Cols[1], 'map byte1 -> col1');
  CheckEqual(1, Cols[2], 'map byte2 -> col1');
  CheckEqual(1, Cols[3], 'map end -> col1');
  CheckEqual(' ', CellGlyphAsString(B.CellAt(1, 0)^),
    'nothing after width-1 cluster');
  B.Free;
end;

{ E3-T3 F29（先测后判的证据面）：真实 tokenizer 对多字节源行**确实**产出
  落字素内部的边界——'echo e'+U+0301 切成 [5,6)词 + [6,8)续段（字节 6 是
  字素内部）；keycap 切成 '1' 数字 [0,1) + VS16/组合键 [1,7)；'a'+ZWJ 切成
  [0,1)词 + [1,8)续段。吸附把这三类边界归一，渲染输出逐 cell 如下锁定。 }
procedure TestGraphemeSnapRealTokenizer;
var
  B: TBuffer;
  V: TScrollbackViewLine;
  Cols: TColMapArray;
  A: TStyle;
  Syn: array of TTuiSyntaxStyle;
  Tk: TTuiTokenArray;
  LAccent, LKeycap, LZwj: AnsiString;
begin
  A := Default(TStyle);
  A.Fg := RgbColor(1, 2, 3);
  A.Bg := RgbColor(4, 5, 6);
  SetLength(Syn, 9);
  Syn[Ord(tkNumber)].Fg := RgbColor(50, 50, 50);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, 2), CELL_EMPTY);
  Cols := nil;
  V := Default(TScrollbackViewLine);

  { 'echo e'+U+0301：token 切点在字素内部（字节 6），渲染不得切 }
  LAccent := 'e' + #$CC#$81;
  Tk := TokenizeLine('echo ' + LAccent, lgShell);
  CheckEqual(4, System.Length(Tk), 'accent line token count');
  CheckEqual(5, Tk[2].ByteFrom, 'word e starts at byte5');
  CheckEqual(6, Tk[3].ByteFrom,
    'tokenizer continuation starts mid-cluster (byte6) - raw byte walk');
  CheckEqual(2, Tk[3].ByteLen, 'continuation = combining mark 2 bytes');
  V.Text := 'echo ' + LAccent;
  V.Tokens := Tk;
  RenderRow(B, 0, V, A, Syn, Cols);
  CheckEqual('e', CellGlyphAsString(B.CellAt(0, 0)^), 'echo e at col0');
  CheckEqual(LAccent, CellGlyphAsString(B.CellAt(5, 0)^),
    'e+U+0301 whole at col5 (accent not dropped)');
  CheckEqual(1, Integer(B.CellAt(5, 0)^.Width), 'cluster width 1 at col5');
  CheckEqual(' ', CellGlyphAsString(B.CellAt(6, 0)^),
    'no split byte cell at col6');

  { keycap：VS16 + U+20E3（宽 0 续段）——'1' 数字 token 吸附后拥有全簇 }
  LKeycap := '1' + #$EF#$B8#$8F + #$E2#$83#$A3;
  Tk := TokenizeLine(LKeycap, lgShell);
  CheckEqual(2, System.Length(Tk), 'keycap token count');
  CheckEqual(Integer(Ord(tkNumber)), Integer(Ord(Tk[0].Kind)), 'keycap number kind');
  CheckEqual(1, Tk[0].ByteLen, 'number token = base byte only (mid-grapheme end)');
  V.Text := LKeycap;
  V.Tokens := Tk;
  RenderRow(B, 1, V, A, Syn, Cols);
  CheckEqual(LKeycap, CellGlyphAsString(B.CellAt(0, 1)^),
    'keycap whole at col0 (VS16+U+20E3 kept)');
  CheckEqual(2, Integer(B.CellAt(0, 1)^.Width), 'keycap width 2');
  CheckTrue(ColorEquals(B.CellAt(0, 1)^.Fg, Syn[Ord(tkNumber)].Fg),
    'keycap takes number color');
  CheckTrue(B.CellAt(1, 1)^.Skip, 'keycap continuation skip');
  CheckEqual(2, Cols[1], 'map byte1 -> col2');

  { 'a'+ZWJ：字节 1 是字素内部（a+ZWJ 同簇）；emoji 是独立字素 }
  LZwj := 'a' + #$E2#$80#$8D + #$F0#$9F#$91#$A8;
  Tk := TokenizeLine(LZwj, lgShell);
  CheckEqual(2, System.Length(Tk), 'zwj token count');
  CheckEqual(8, Tk[1].ByteFrom + Tk[1].ByteLen, 'continuation token to line end');
  V := Default(TScrollbackViewLine);
  V.Text := LZwj;
  V.Tokens := Tk;
  RenderRow(B, 0, V, A, Syn, Cols);
  CheckEqual('a' + #$E2#$80#$8D, CellGlyphAsString(B.CellAt(0, 0)^),
    'a+ZWJ cluster whole (joiner kept)');
  CheckEqual(1, Integer(B.CellAt(0, 0)^.Width), 'a+ZWJ width 1');
  CheckEqual(#$F0#$9F#$91#$A8, CellGlyphAsString(B.CellAt(1, 0)^),
    'man emoji at col1');
  CheckEqual(2, Integer(B.CellAt(1, 0)^.Width), 'emoji width 2');
  CheckTrue(B.CellAt(2, 0)^.Skip, 'emoji continuation skip');
  CheckEqual(1, Cols[1], 'map byte1 (inside a+ZWJ) -> col1');
  CheckEqual(3, Cols[8], 'end -> col3');

  { CJK 普通行：tokenizer 不切字素（整段归文本），边界全对齐——对照面 }
  Tk := TokenizeLine('echo 中文', lgShell);
  CheckEqual(2, System.Length(Tk), 'cjk line tokens (whole text runs)');
  V := Default(TScrollbackViewLine);
  V.Text := 'echo 中文';
  V.Tokens := Tk;
  RenderRow(B, 1, V, A, Syn, Cols);
  CheckEqual('中', CellGlyphAsString(B.CellAt(5, 1)^), 'cjk cell whole');
  CheckEqual(2, Integer(B.CellAt(5, 1)^.Width), 'cjk width 2');
  CheckTrue(B.CellAt(6, 1)^.Skip, 'cjk continuation skip');
  CheckEqual('文', CellGlyphAsString(B.CellAt(7, 1)^), 'second cjk cell whole');
  CheckEqual(9, Cols[11], 'cjk line end col9 (echo_ = 5 cols + 2+2)');
  B.Free;
end;

{ E3-T3 F29：选区 run 投影（列域）在 CJK 上逐 cell 锁定：run 由 scrollback
  按字素生成（AddSelRuns 逐字素走 RowDisplayStep），列切点必落字素边界，
  经 ColToByte 反查字节后反色覆盖整字素；宽字素续格是 skip 格（不反色），
  行尾 run 之后无越界写入。 }
procedure TestGraphemeSelRunProjection;
var
  B: TBuffer;
  V: TScrollbackViewLine;
  Cols: TColMapArray;
  A: TStyle;
  Syn: array of TTuiSyntaxStyle;
begin
  A := Default(TStyle);
  A.Fg := RgbColor(1, 2, 3);
  A.Bg := RgbColor(4, 5, 6);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, 2), CELL_EMPTY);
  Cols := nil;
  V := Default(TScrollbackViewLine);
  V.Text := 'ab中文cd';
  SetLength(V.SelRuns, 1);
  V.SelRuns[0].ColFrom := 2;              { '中' 首列 }
  V.SelRuns[0].ColTo := 6;                { '文' 之后 }
  RenderRow(B, 0, V, A, Syn, Cols);
  CheckEqual('a', CellGlyphAsString(B.CellAt(0, 0)^), 'pre-run a');
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, A.Fg), 'a base fg');
  CheckEqual('b', CellGlyphAsString(B.CellAt(1, 0)^), 'pre-run b');
  CheckEqual('中', CellGlyphAsString(B.CellAt(2, 0)^), 'run cjk1 whole');
  CheckTrue(ColorEquals(B.CellAt(2, 0)^.Fg, A.Bg), 'cjk1 inverted fg');
  CheckTrue(ColorEquals(B.CellAt(2, 0)^.Bg, A.Fg), 'cjk1 inverted bg');
  CheckTrue(B.CellAt(3, 0)^.Skip, 'cjk1 continuation skip (not inverted)');
  CheckEqual('文', CellGlyphAsString(B.CellAt(4, 0)^), 'run cjk2 whole');
  CheckTrue(ColorEquals(B.CellAt(4, 0)^.Fg, A.Bg), 'cjk2 inverted fg');
  CheckTrue(B.CellAt(5, 0)^.Skip, 'cjk2 continuation skip');
  CheckEqual('c', CellGlyphAsString(B.CellAt(6, 0)^), 'post-run c');
  CheckTrue(ColorEquals(B.CellAt(6, 0)^.Fg, A.Fg), 'c base fg (run ended)');
  CheckEqual('d', CellGlyphAsString(B.CellAt(7, 0)^), 'post-run d');

  { run 覆盖行尾宽字（ColTo = 行尾列 4）：整字素反色，行尾后无写入 }
  V := Default(TScrollbackViewLine);
  V.Text := 'ab中';
  SetLength(V.SelRuns, 1);
  V.SelRuns[0].ColFrom := 2;
  V.SelRuns[0].ColTo := 4;
  RenderRow(B, 1, V, A, Syn, Cols);
  CheckEqual('中', CellGlyphAsString(B.CellAt(2, 1)^), 'eol selected cjk whole');
  CheckTrue(ColorEquals(B.CellAt(2, 1)^.Fg, A.Bg), 'eol cjk inverted');
  CheckTrue(B.CellAt(3, 1)^.Skip, 'eol cjk continuation skip');
  CheckEqual(' ', CellGlyphAsString(B.CellAt(4, 1)^), 'nothing beyond line end');
  CheckEqual(4, Cols[5], 'eol end col 4');
  B.Free;
end;

{ E3-T3 F29：行尾（caret 定位面）——宽 2 字素在行尾占满 2 列后结束，
  光标块所在列（= 行显示宽）不落任何 cell 写入；零宽续段（组合符）在行尾
  整簇保持一个 cell（含续段字节），行显示宽按字素计。 }
procedure TestGraphemeLineEnd;
var
  B: TBuffer;
  V: TScrollbackViewLine;
  Cols: TColMapArray;
  A: TStyle;
  Syn: array of TTuiSyntaxStyle;
  LAccent: AnsiString;
begin
  A := Default(TStyle);
  A.Fg := RgbColor(1, 2, 3);
  A.Bg := RgbColor(4, 5, 6);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, 2), CELL_EMPTY);
  Cols := nil;
  V := Default(TScrollbackViewLine);
  V.Text := '中';
  RenderRow(B, 0, V, A, Syn, Cols);
  CheckEqual('中', CellGlyphAsString(B.CellAt(0, 0)^), 'eol wide cell whole');
  CheckEqual(2, Integer(B.CellAt(0, 0)^.Width), 'eol wide width 2');
  CheckTrue(B.CellAt(1, 0)^.Skip, 'eol wide continuation skip');
  CheckEqual(' ', CellGlyphAsString(B.CellAt(2, 0)^), 'caret col blank');
  CheckEqual(2, Cols[3], 'wide eol end col 2');
  CheckEqual(2, RowDisplayCol(V.Text, 3), 'cursor at byte end -> col2');

  { 行尾零宽续段：x + U+0301 是一簇（宽 1），字节 1/2 是族内字节 }
  LAccent := 'x' + #$CC#$81;
  V := Default(TScrollbackViewLine);
  V.Text := LAccent;
  RenderRow(B, 1, V, A, Syn, Cols);
  CheckEqual(LAccent, CellGlyphAsString(B.CellAt(0, 1)^), 'eol cluster whole');
  CheckEqual(1, Integer(B.CellAt(0, 1)^.Width), 'eol cluster width 1');
  CheckEqual(' ', CellGlyphAsString(B.CellAt(1, 1)^), 'nothing after cluster');
  CheckEqual(1, Cols[3], 'cluster eol end col 1');
  CheckEqual(1, RowDisplayCol(LAccent, 3), 'cursor at cluster end -> col1');

  { 行尾宽字 + 选中（run 列 0..2）：整字素反色 }
  V := Default(TScrollbackViewLine);
  V.Text := '中';
  SetLength(V.SelRuns, 1);
  V.SelRuns[0].ColFrom := 0;
  V.SelRuns[0].ColTo := 2;
  RenderRow(B, 0, V, A, Syn, Cols);
  CheckEqual('中', CellGlyphAsString(B.CellAt(0, 0)^), 'eol selected wide whole');
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, A.Bg), 'eol selected inverted');
  B.Free;
end;

{ t04 单入口内聚：Render 规范形每行每帧选区哈希恰一次（比较与回填复用）；
  未命中帧与命中帧均成立；命中帧零重写 }
procedure TestSingleEntryHashOnce;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  F: TScrollbackFoldOptions;
begin
  M := MakeModel('l1'#10'l2'#10'l3');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  F := Default(TScrollbackFoldOptions);
  R.Render(M, 0, B, DefaultRenderTheme(Th), F, Default(TTextSelection), BH, 0, False);
  CheckEqual(3, R.LastFrameRows, 'rows = 3');
  CheckEqual(R.LastFrameRows, R.LastFrameHashEvals, 'hash once per row (miss)');
  CheckEqual('l1', TrimRight(RowAsString(B, 0)), 'single entry row0');
  B.DirtyRows := 0;
  R.Render(M, 0, B, DefaultRenderTheme(Th), F, Default(TTextSelection), BH, 0, False);
  CheckEqual(R.LastFrameRows, R.LastFrameHashEvals, 'hash once per row (hit)');
  CheckTrue(B.DirtyRows = 0, 'hit frame writes nothing');
  R.Free;
  B.Free;
  M.Free;
end;

{ B-wire tool 行流经 VTE 可视化：SGR 原文经 RenderToolBlock 落 buffer
  时已去转义，文本行可读 }
procedure TestToolVteWiredRender;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LMsg: TMessage;
  LRow: string;
begin
  Snap := Default(TSessionSnapshot);
  LMsg := Default(TMessage);
  LMsg.Id := 'a1';
  LMsg.Role := mrAssistant;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkToolUse;
  LMsg.Parts[0].ToolUse.Id := 'c-1';
  LMsg.Parts[0].ToolUse.Name := 'Exec';
  SetLength(Snap.Messages, 1);
  Snap.Messages[0] := LMsg;
  M := TScrollbackModel.Create(Snap);
  try
    M.SetWrapWidth(BW);
    B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
    Th := TuiThemeBuild(ttGrokNight);
    R := TScrollbackRenderer.Create;
    try
      R.Render(M, 0, B, DefaultRenderTheme(Th),
        Default(TScrollbackFoldOptions), Default(TTextSelection), BH, 0, False);
      LRow := TrimRight(RowAsString(B, 0));
      CheckTrue(Pos('Exec', LRow) > 0, 'tool call row rendered');
    finally
      R.Free;
      B.Free;
    end;
  finally
    M.Free;
  end;
end;

{ G11 双图快照 → 模型（两条 mrUser + pkImage 消息，各成 sbImage 块） }
procedure FillTwoImageSnap(var ASnap: TSessionSnapshot; const APngA,
  APngB: TBytes);
var
  LMsg: TMessage;
begin
  ASnap := Default(TSessionSnapshot);
  SetLength(ASnap.Messages, 2);
  LMsg := Default(TMessage);
  LMsg.Id := 'i1';
  LMsg.Role := mrUser;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkImage;
  LMsg.Parts[0].ImageRef :=
    'data:image/png;base64,' + Base64Encode(APngA);
  ASnap.Messages[0] := LMsg;
  LMsg := Default(TMessage);
  LMsg.Id := 'i2';
  LMsg.Role := mrUser;
  SetLength(LMsg.Parts, 1);
  LMsg.Parts[0].Kind := pkImage;
  LMsg.Parts[0].ImageRef :=
    'data:image/png;base64,' + Base64Encode(APngB);
  ASnap.Messages[1] := LMsg;
end;

{ G11 像素路 LRU 命中零重解：两张不同真 PNG 同屏，像素模式连渲两帧；
  HalfDecodeCount == 2（每图各解一次，次帧零新解），两帧像素逐行一致。
  驱动真实 shipped 入口 R.Render（像素协议 True）+ 真实解码面。 }
procedure TestPixelLruDecodeCount;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LPixA, LPixB, LPngA, LPngB: TBytes;
  LFirst, LSecond, LExp: string;
  I: Integer;
const
  HalfGlyph = #$E2#$96#$80;
begin
  SetLength(LPixA, 16);
  LPixA[0] := 255; LPixA[1] := 0; LPixA[2] := 0; LPixA[3] := 255;
  LPixA[4] := 0; LPixA[5] := 255; LPixA[6] := 0; LPixA[7] := 255;
  LPixA[8] := 0; LPixA[9] := 0; LPixA[10] := 255; LPixA[11] := 255;
  LPixA[12] := 255; LPixA[13] := 255; LPixA[14] := 0; LPixA[15] := 255;
  SetLength(LPixB, 16);
  LPixB[0] := 255; LPixB[1] := 255; LPixB[2] := 255; LPixB[3] := 255;
  LPixB[4] := 0; LPixB[5] := 0; LPixB[6] := 0; LPixB[7] := 255;
  LPixB[8] := 128; LPixB[9] := 128; LPixB[10] := 128; LPixB[11] := 255;
  LPixB[12] := 64; LPixB[13] := 0; LPixB[14] := 0; LPixB[15] := 255;
  LPngA := PngEncodeRgba(LPixA, 2, 2);
  LPngB := PngEncodeRgba(LPixB, 2, 2);
  FillTwoImageSnap(Snap, LPngA, LPngB);
  M := TScrollbackModel.Create(Snap);
  M.SetWrapWidth(40);
  CheckEqual(2, M.BlockCount, 'two image blocks');
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 44), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 40, 0, True);
  CheckEqual(2, R.HalfDecodeCount, 'pixel frame1 decodes once per image');
  LExp := '';
  for I := 1 to 40 do
    LExp := LExp + HalfGlyph;
  CheckEqual(LExp, RowAsString(B, 0), 'pixel image A painted');
  CheckEqual(LExp, RowAsString(B, 20), 'pixel image B painted');
  LFirst := '';
  for I := 0 to 39 do
    LFirst := LFirst + RowAsString(B, I);
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 40, 0, True);
  CheckEqual(2, R.HalfDecodeCount, 'pixel frame2 zero new decodes (LRU hit)');
  LSecond := '';
  for I := 0 to 39 do
    LSecond := LSecond + RowAsString(B, I);
  CheckEqual(LFirst, LSecond, 'pixel frames identical');
  R.Free;
  B.Free;
  M.Free;
end;

{ G11 半块路 LRU 命中零重解：同上模型半块模式连渲两帧，计数同样 == 2。
  改前 FHalfCache 零初始化（len=0 永不命中）→ 首帧即 40 次解码，先红。 }
procedure TestHalfLruDecodeCount;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  Snap: TSessionSnapshot;
  LPixA, LPixB, LPngA, LPngB: TBytes;
  LExp: string;
  I: Integer;
const
  HalfGlyph = #$E2#$96#$80;
begin
  SetLength(LPixA, 16);
  LPixA[0] := 255; LPixA[1] := 0; LPixA[2] := 0; LPixA[3] := 255;
  LPixA[4] := 0; LPixA[5] := 255; LPixA[6] := 0; LPixA[7] := 255;
  LPixA[8] := 0; LPixA[9] := 0; LPixA[10] := 255; LPixA[11] := 255;
  LPixA[12] := 255; LPixA[13] := 255; LPixA[14] := 0; LPixA[15] := 255;
  SetLength(LPixB, 16);
  LPixB[0] := 255; LPixB[1] := 255; LPixB[2] := 255; LPixB[3] := 255;
  LPixB[4] := 0; LPixB[5] := 0; LPixB[6] := 0; LPixB[7] := 255;
  LPixB[8] := 128; LPixB[9] := 128; LPixB[10] := 128; LPixB[11] := 255;
  LPixB[12] := 64; LPixB[13] := 0; LPixB[14] := 0; LPixB[15] := 255;
  LPngA := PngEncodeRgba(LPixA, 2, 2);
  LPngB := PngEncodeRgba(LPixB, 2, 2);
  FillTwoImageSnap(Snap, LPngA, LPngB);
  M := TScrollbackModel.Create(Snap);
  M.SetWrapWidth(40);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, 40, 44), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 40, 0, False);
  CheckEqual(2, R.HalfDecodeCount, 'half frame1 decodes once per image');
  LExp := '';
  for I := 1 to 40 do
    LExp := LExp + HalfGlyph;
  CheckEqual(LExp, RowAsString(B, 0), 'half image A painted');
  CheckEqual(LExp, RowAsString(B, 20), 'half image B painted');
  R.Render(M, 0, B, DefaultRenderTheme(Th),
    Default(TScrollbackFoldOptions), Default(TTextSelection), 40, 0, False);
  CheckEqual(2, R.HalfDecodeCount, 'half frame2 zero new decodes (LRU hit)');
  R.Free;
  B.Free;
  M.Free;
end;

{ G11 span 索引等价：Build+Lookup 与逐行线性扫逐项一致
  （归属/无归属/间隙/越界/空表；弱化判定同值）。
  旧 ChromeDimmed 未导出，其语义已单源收敛为 Indexed∘Linear（见 render 实现），
  故 Lookup==Linear 蕴含弱化等价；另加手工弱化期望值锁定。 }
procedure TestSpanIndexEquiv;
var
  Spans: array of TTreeFoldSpan;
  View: array of TScrollbackViewLine;
  Idx: TViewportSpanIndex;
  B: Integer;
begin
  SetLength(Spans, 3);
  Spans[0].BlockFrom := 0; Spans[0].BlockTo := 1;
  Spans[0].Summary := 'a'; Spans[0].Collapsed := False;
  Spans[0].State := rsDone;
  Spans[1].BlockFrom := 2; Spans[1].BlockTo := 5;
  Spans[1].Summary := 'b'; Spans[1].Collapsed := False;
  Spans[1].State := rsActive;
  Spans[2].BlockFrom := 7; Spans[2].BlockTo := 7;
  Spans[2].Summary := 'c'; Spans[2].Collapsed := False;
  Spans[2].State := rsDone;
  { 块 6 为间隙（无归属），块 8 越出末窗 }
  SetLength(View, 9);
  for B := 0 to 8 do
    View[B].BlockIndex := B;
  BuildViewportSpanIndexFromView(View, 9, Spans, Idx);
  CheckEqual(0, Idx.FirstBlock, 'index first block');
  CheckEqual(8, Idx.LastBlock, 'index last block');
  for B := 0 to 8 do
    CheckEqual(SpanIndexOfBlock(Spans, B), ViewportSpanLookup(Idx, B),
      'lookup==linear block ' + IntToStr(B));
  CheckEqual(-1, ViewportSpanLookup(Idx, -1), 'negative block -1');
  CheckEqual(-1, ViewportSpanLookup(Idx, 9), 'beyond range -1');
  CheckEqual(-1, ViewportSpanLookup(Idx, 100), 'far beyond -1');
  { 弱化手工期望：旧窗 done → 弱化；末窗 done/进行中 → 不弱化；无归属 → 不弱化 }
  CheckTrue(ChromeDimmedIndexed(Spans, ViewportSpanLookup(Idx, 0)),
    'old done window dimmed');
  CheckTrue(ChromeDimmedIndexed(Spans, ViewportSpanLookup(Idx, 1)),
    'old done window tail dimmed');
  CheckFalse(ChromeDimmedIndexed(Spans, ViewportSpanLookup(Idx, 2)),
    'active window bright');
  CheckFalse(ChromeDimmedIndexed(Spans, ViewportSpanLookup(Idx, 7)),
    'latest done window bright');
  CheckFalse(ChromeDimmedIndexed(Spans, ViewportSpanLookup(Idx, 6)),
    'gap block bright');
  CheckFalse(ChromeDimmedIndexed(Spans, ViewportSpanLookup(Idx, 8)),
    'ungrouped block bright');
  { 空表：索引仍建（区间在），查询恒 -1，弱化恒 False }
  SetLength(Spans, 0);
  BuildViewportSpanIndexFromView(View, 9, Spans, Idx);
  CheckEqual(-1, ViewportSpanLookup(Idx, 0), 'empty spans lookup -1');
  CheckFalse(ChromeDimmedIndexed(Spans, -1), 'empty spans not dimmed');
  CheckFalse(ChromeDimmedIndexed(Spans, 0), 'empty spans idx0 invalid');
end;

{ G11 滚动回看 tokenize 零重复（计数探针）：百行 bash 围栏，视口 40；
  frame1 Row0=0（39 行新调用）→ frame2 Row0=10（只为新露出的 10 行新增）→
  frame3 Row0=0（零新增，命中缓存）。驱动真实 R.Render 全路径。 }
procedure TestTokenizeScrollbackNoRepeat;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LText: string;
  I, C1, C2, C3: Integer;
begin
  LText := '```bash';
  for I := 1 to 100 do
    LText := LText + #10 + 'echo line' + IntToStr(I);
  LText := LText + #10 + '```';
  M := MakeModel(LText);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  C1 := R.TokenizeCalls;
  CheckEqual(40, C1, 'frame1 tokenizes 40 rows (fence line + 39 code rows)');
  R.Render(M, 10, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  C2 := R.TokenizeCalls;
  CheckEqual(10, C2 - C1, 'frame2 only 10 new rows tokenized');
  R.Render(M, 0, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  C3 := R.TokenizeCalls;
  CheckEqual(C2, C3, 'frame3 scrollback zero new tokenize');
  CheckTrue(R.TokenizeHits > 0, 'cache hits recorded');
  R.Free;
  B.Free;
  M.Free;
end;

{ G11 围栏同块滚动增量：60 行 bash 围栏，Row0=1 全扫一次；
  Row0=5 同块下滚走 resume（FullScans 不增，Resumes=1），高亮与全扫一致；
  回滚 Row0=1 走全扫。驱动真实 R.Render + 只读计数探针。 }
procedure TestFenceScrollResume;
var
  M: TScrollbackModel;
  R: TScrollbackRenderer;
  B: TBuffer;
  Th: TTuiTheme;
  LText: string;
  I, F1: Integer;
begin
  LText := '```bash'#10'if a; then echo b';
  for I := 2 to 59 do
    LText := LText + #10 + 'echo p' + IntToStr(I);
  LText := LText + #10 + 'if x; then echo y'#10 + '```';
  M := MakeModel(LText);
  B := TBuffer.CreateFilled(TRect.Make(0, 0, BW, BH), CELL_EMPTY);
  Th := TuiThemeBuild(ttGrokNight);
  R := TScrollbackRenderer.Create;
  R.Render(M, 1, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  F1 := R.FenceFullScans;
  CheckEqual(1, F1, 'frame1 one full scan');
  CheckEqual(0, R.FenceResumes, 'frame1 no resume');
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.SyntaxPalette[tkKeyword].Fg),
    'keyword colored after full scan');
  R.Render(M, 5, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  CheckEqual(F1, R.FenceFullScans, 'scroll down no new full scan');
  CheckEqual(1, R.FenceResumes, 'scroll down one resume');
  { 行 5 为 'echo p5' 纯文本行：resume 状态正确 → 基础色（非关键字色） }
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.Text),
    'plain row base style after resume');
  { 大跨度同块下滚（Row0=60，关键字行）：resume 长增量仍与全扫一致 }
  R.Render(M, 60, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  CheckEqual(F1, R.FenceFullScans, 'long scroll down no new full scan');
  CheckEqual(2, R.FenceResumes, 'long scroll down second resume');
  CheckTrue(ColorEquals(B.CellAt(0, 0)^.Fg, Th.SyntaxPalette[tkKeyword].Fg),
    'keyword still colored after long resume');
  R.Render(M, 1, B, DefaultRenderTheme(Th), Default(TScrollbackFoldOptions));
  CheckEqual(F1 + 1, R.FenceFullScans, 'scroll up full rescan');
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
  T.Test('image crop top (K60)', @TestImageRenderCropTop);
  T.Test('image halfblock (K55)', @TestImageRenderHalfBlock);
  T.Test('image halfband (K60)', @TestImageRenderHalfBand);
  T.Test('mermaid render (K24)', @TestMermaidRender);
  T.Test('mermaid afford dim (K39)', @TestMermaidAffordDim);
  T.Test('chrome map view row (S46)', @TestChromeMapViewRow);
  T.Test('chrome dim old window (D2)', @TestChromeDimOldWindow);
  T.Test('chrome dim flip (D2)', @TestChromeDimFlip);
  T.Test('sel runs hash core single-source', @TestSelRunsHash);
  T.Test('single entry hash once (t04)', @TestSingleEntryHashOnce);
  T.Test('half lru hit evict (T2 C3)', @TestHalfLru);
  T.Test('invert single source (T2 C5)', @TestInvertSingleSource);
  T.Test('tab display single source (R27)', @TestTabDisplaySingleSource);
  { E3-T3 F29：unicode 字素边界断言组（先测后判 → render.row 单点吸附） }
  T.Test('unicode 字素边界：token 段吸附 (E3-T3 F29)',
    @TestGraphemeSnapMidToken);
  T.Test('unicode 字素边界：真实 tokenizer 吸附 (E3-T3 F29)',
    @TestGraphemeSnapRealTokenizer);
  T.Test('unicode 字素边界：选区 run 投影 (E3-T3 F29)',
    @TestGraphemeSelRunProjection);
  T.Test('unicode 字素边界：行尾零宽/宽字 (E3-T3 F29)',
    @TestGraphemeLineEnd);
  { t13h 补一条真覆盖洞：TestSyntaxColoring 一直只声明、从未注册进 T.Test
    —— 整条「围栏 → tokenize → 分色」渲染链**零活门测**，所以滚进代码块中段
    语法高亮整块消失这件事没人发现。两条一起注册。 }
  T.Test('syntax coloring (S17b)', @TestSyntaxColoring);
  T.Test('syntax coloring scrolled into fence (t13h)',
    @TestSyntaxColoringScrolledIntoFence);
  T.Test('tool vte wired render (B-wire)', @TestToolVteWiredRender);
  T.Test('pixel lru decode count (G11)', @TestPixelLruDecodeCount);
  T.Test('half lru decode count (G11)', @TestHalfLruDecodeCount);
  T.Test('span index equiv (G11)', @TestSpanIndexEquiv);
  T.Test('tokenize scrollback no repeat (G11)',
    @TestTokenizeScrollbackNoRepeat);
  T.Test('fence scroll resume (G11)', @TestFenceScrollResume);

  if not T.Run then
    Halt(1);
end.
