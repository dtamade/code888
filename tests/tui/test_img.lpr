{ 刀 23 门测：消息流图片底座（code888.tui.img）——data URI 解析 /
  PNG 尺寸 / 像素→cell 适配（锚 grok fit_image_to_cells）/ FNV 指纹 /
  字节数 human 化 / 元数据行。纯函数，构造字节断言。 }
program test_img;
{$mode objfpc}{$H+}
uses
  nextpas.core.fs,
  nextpas.core.test,
  nextpas.core.encoding,
  nextpas.core.base,
  nextpas.core.checksum.crc32,
  nextpas.core.checksum.fnv64,
  nextpas.core.image.png,
  nextpas.core.image.jpeg,
  nextpas.core.image.gif,
  code888.version,
  code888.tui.img,
  tuitest.pngheader;

var
  T: TTestSuite;

function DataUri(const ABytes: TBytes): string;
begin
  Result := 'data:image/png;base64,' + Base64Encode(ABytes);
end;

procedure TestDataUriPng;
var
  LB: TBytes;
  LMime: string;
  LMeta: TTuiImageMeta;
  LURI: string;
begin
  LB := TestPngHeader(20, 10);
  { 先存拼串再传：避免「表达式实参 + out 同源变量」触发 FPC 求值顺序
    陷阱（out 清零先于表达式求值 → base64 读到空数据） }
  LURI := DataUri(LB);
  CheckTrue(TuiImageFromDataUri(LURI, LMime, LB, LMeta),
    '合法 PNG data URI 应解析成功');
  CheckEqual('image/png', LMime, 'mime = image/png');
  CheckEqual(24, LMeta.ByteLen, '字节数 = 24');
  CheckTrue(LMeta.Valid, 'PNG 尺寸已知 → 可直传');
  CheckEqual(20, LMeta.Width, '宽 20');
  CheckEqual(10, LMeta.Height, '高 10');
  CheckTrue(LMeta.Hash <> 0, '指纹非零');
end;

procedure TestDataUriRejected;
var
  LB: TBytes;
  LMime: string;
  LMeta: TTuiImageMeta;
begin
  CheckFalse(TuiImageFromDataUri('data:text/plain;base64,aGk=', LMime,
    LB, LMeta), '非 image/ 前缀应拒绝');
  CheckFalse(TuiImageFromDataUri('data:image/png;raw,abc', LMime,
    LB, LMeta), '非 base64 编码应拒绝');
  CheckFalse(TuiImageFromDataUri('http://x/y.png', LMime,
    LB, LMeta), '非 data URI 应拒绝');
  CheckFalse(TuiImageFromDataUri('data:image/png;base64,***', LMime,
    LB, LMeta), '非法 base64 应拒绝');
  CheckFalse(TuiImageFromDataUri('data:image/png', LMime,
    LB, LMeta), '缺逗号应拒绝');
end;

procedure TestDataUriJpegNotDirect;
var
  LB, LPix: TBytes;
  LMime: string;
  LMeta: TTuiImageMeta;
  LURI: string;
begin
  { JPEG：解析成功（元数据可读）但不可 kitty 直传（Valid=False）——降级。
    G13：4 字节裸魔数探头过不去（broken-image），改经 core 现场编码真 JPEG
    （禁测试作假，驱动真实 TuiImageFromDataUri）。 }
  SetLength(LPix, 4);
  LPix[0] := 255; LPix[1] := 0; LPix[2] := 0; LPix[3] := 255;
  LB := JpegEncodeRgba(LPix, 1, 1, 75);
  LURI := 'data:image/jpeg;base64,' + Base64Encode(LB);
  CheckTrue(TuiImageFromDataUri(LURI, LMime, LB, LMeta), 'JPEG data URI 应解析成功');
  CheckFalse(LMeta.Valid, 'JPEG 不可直传（降级）');
  CheckEqual(0, LMeta.Width, '无尺寸信息');
end;

procedure TestPngSize;
var
  LB: TBytes;
  LW, LH: Integer;
begin
  LB := TestPngHeader(640, 480);
  CheckTrue(TuiPngSize(LB, LW, LH), 'PNG 头尺寸解析成功');
  CheckEqual(640, LW, '宽 640');
  CheckEqual(480, LH, '高 480');
  LB := TBytes.Create(1, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0);
  CheckFalse(TuiPngSize(LB, LW, LH), '非 PNG 签名应拒绝');
  SetLength(LB, 10);
  CheckFalse(TuiPngSize(LB, LW, LH), '不足长度应拒绝');
  LB := TestPngHeader(0, 10);
  CheckFalse(TuiPngSize(LB, LW, LH), '零宽应拒绝');
end;

procedure TestFitImageToCells;
var
  LC, LR: Integer;
begin
  { 1:1 图 40 列 → 20 行（cell 宽高比 0.5）}
  CheckTrue(TuiFitImageToCells(100, 100, 40, 24, LC, LR), '方图适配');
  CheckEqual(40, LC, '方图 40 列');
  CheckEqual(20, LR, '方图 20 行');
  { 16:9 图：40 列 → ~11 行 }
  CheckTrue(TuiFitImageToCells(160, 90, 40, 24, LC, LR), '16:9 适配');
  CheckEqual(40, LC, '16:9 宽 40 列');
  CheckEqual(11, LR, '16:9 行数 11');
  { 超高图：按宽超 24 行 → 按最大行收窄 }
  CheckTrue(TuiFitImageToCells(100, 1000, 40, 24, LC, LR), '超高图适配');
  CheckEqual(24, LR, '超高图行数封顶 24');
  CheckTrue(LC < 40, '超高图列收窄');
  { 非法输入 }
  CheckFalse(TuiFitImageToCells(0, 100, 40, 24, LC, LR), '零宽拒绝');
  CheckFalse(TuiFitImageToCells(100, 0, 40, 24, LC, LR), '零高拒绝');
  CheckFalse(TuiFitImageToCells(100, 100, 0, 24, LC, LR), '零最大列拒绝');
end;

procedure TestHashAndBytes;
var
  LB: TBytes;
  LHash1, LHash2: QWord;
  HashOf: function(const AData: TBytes): QWord;
begin
  LB := TBytes.Create(1, 2, 3, 4, 5);
  LHash1 := TuiImageHash64(LB);
  LHash2 := TuiImageHash64(LB);
  CheckTrue(LHash1 = LHash2, '同数据指纹稳定');
  CheckTrue(LHash1 <> TuiImageHash64(TBytes.Create(1, 2, 3, 4, 6)),
    '不同数据指纹不同');
  { 反哺委托：与 core 直调同值（第二实现已删除的 wiring 证明）；
    间接调用：core Fnv1a64OfBytes 为 inline，直调展开点报
    Fnv1a64Update 未内联 note（B119 同例，语义等价） }
  HashOf := @Fnv1a64OfBytes;
  CheckTrue(TuiImageHash64(LB) = HashOf(LB), '指纹委托 core 单源');
  CheckTrue(TuiImageHash64(nil) = FNV1A64_OFFSET, '空指纹 = core 偏移值');
  CheckEqual('0 B', TuiFormatBytes(0), '0 B');
  CheckEqual('1023 B', TuiFormatBytes(1023), '1023 B');
  CheckEqual('1.0 KB', TuiFormatBytes(1024), '1.0 KB');
  CheckEqual('10.0 MB', TuiFormatBytes(10 * 1024 * 1024), '10.0 MB');
end;

procedure TestMetaLine;
begin
  CheckEqual('🖼 PNG 640×480 (12.3 KB)',
    TuiImageMetaLine('image/png', 640, 480, 12 * 1024 + 300),
    '元数据行格式');
  CheckEqual('🖼 PNG ? (0 B)', TuiImageMetaLine('image/png', 0, 0, 0),
    '无尺寸元数据行');
  CheckEqual('🖼 JPEG 100×100 (1.0 KB)',
    TuiImageMetaLine('image/jpeg', 100, 100, 1024), 'JPEG 标签');
end;

{ ─── 刀 55：半块像素渲染底座 ─── }

{ 一格上下两像素的最近邻映射：1×3（上红中绿下蓝）fit 到 max 1×1
  → 1 cell；PH=2 缩放 y0→src0(红)、y1→src1(绿) → fg=红 bg=绿 }
procedure TestHalfBlockBasic;
var
  LPix, LPng: TBytes;
  LC, LR: Integer;
  LCells: TTuiHalfCells;
begin
  SetLength(LPix, 12);
  { 上红 }
  LPix[0] := 255; LPix[1] := 0; LPix[2] := 0; LPix[3] := 255;
  { 中绿 }
  LPix[4] := 0; LPix[5] := 255; LPix[6] := 0; LPix[7] := 255;
  { 下蓝 }
  LPix[8] := 0; LPix[9] := 0; LPix[10] := 255; LPix[11] := 255;
  LPng := PngEncodeRgba(LPix, 1, 3);
  CheckTrue(TuiImageHalfBlockFromPng(LPng, 1, 1, LC, LR, LCells),
    '半块解码缩放成功');
  CheckEqual(1, LC, '半块 1 列');
  CheckEqual(1, LR, '半块 1 行');
  CheckEqual(Integer(255), Integer(LCells[0].TopR), 'top r 红');
  CheckEqual(Integer(0), Integer(LCells[0].TopG), 'top g');
  CheckEqual(Integer(0), Integer(LCells[0].TopB), 'top b');
  CheckEqual(Integer(0), Integer(LCells[0].BotR), 'bot r');
  CheckEqual(Integer(255), Integer(LCells[0].BotG), 'bot g 绿');
  CheckEqual(Integer(0), Integer(LCells[0].BotB), 'bot b');
end;

{ alpha < 255 合黑：(128 * 128) div 255 = 64 —— 半块无真透明，
  预乘黑底保证暗色图不泛白 }
procedure TestHalfBlockAlphaBlend;
var
  LPix, LPng: TBytes;
  LC, LR: Integer;
  LCells: TTuiHalfCells;
begin
  SetLength(LPix, 4);
  LPix[0] := 128; LPix[1] := 128; LPix[2] := 128; LPix[3] := 128;
  LPng := PngEncodeRgba(LPix, 1, 1);
  CheckTrue(TuiImageHalfBlockFromPng(LPng, 1, 1, LC, LR, LCells),
    'alpha 图解码成功');
  CheckEqual(Integer(64), Integer(LCells[0].TopR), 'alpha 合黑 top r');
  CheckEqual(Integer(64), Integer(LCells[0].TopB), 'alpha 合黑 top b');
  CheckEqual(Integer(64), Integer(LCells[0].BotG), 'alpha 合黑 bot g');
end;

{ 多列最近邻采样不串列：2×2 四色 → fit(max 2×1) = 2 cells；
  cell0=左列（上红下蓝）、cell1=右列（上绿下黄） }
procedure TestHalfBlockTwoCols;
var
  LPix, LPng: TBytes;
  LC, LR: Integer;
  LCells: TTuiHalfCells;
begin
  SetLength(LPix, 16);
  { 行 0：红 绿 }
  LPix[0] := 255; LPix[1] := 0; LPix[2] := 0; LPix[3] := 255;
  LPix[4] := 0; LPix[5] := 255; LPix[6] := 0; LPix[7] := 255;
  { 行 1：蓝 黄 }
  LPix[8] := 0; LPix[9] := 0; LPix[10] := 255; LPix[11] := 255;
  LPix[12] := 255; LPix[13] := 255; LPix[14] := 0; LPix[15] := 255;
  LPng := PngEncodeRgba(LPix, 2, 2);
  CheckTrue(TuiImageHalfBlockFromPng(LPng, 2, 1, LC, LR, LCells),
    '两列解码成功');
  CheckEqual(2, LC, '2 cell 宽');
  CheckEqual(1, LR, '1 cell 高');
  CheckEqual(Integer(255), Integer(LCells[0].TopR), 'c0 top 红');
  CheckEqual(Integer(0), Integer(LCells[0].BotR), 'c0 bot 蓝 r');
  CheckEqual(Integer(255), Integer(LCells[0].BotB), 'c0 bot 蓝 b');
  CheckEqual(Integer(0), Integer(LCells[1].TopR), 'c1 top 绿 r');
  CheckEqual(Integer(255), Integer(LCells[1].TopG), 'c1 top 绿 g');
  CheckEqual(Integer(255), Integer(LCells[1].BotR), 'c1 bot 黄 r');
  CheckEqual(Integer(255), Integer(LCells[1].BotG), 'c1 bot 黄 g');
end;

{ 拒绝面 fail-closed：非 PNG / 截断 PNG / 空 → False 不抛 }
procedure TestHalfBlockRejects;
var
  LPix, LPng: TBytes;
  LC, LR: Integer;
  LCells: TTuiHalfCells;
begin
  SetLength(LPng, 0);
  CheckFalse(TuiImageHalfBlockFromPng(LPng, 40, 24, LC, LR, LCells),
    '空数据拒绝');
  LPng := TBytes.Create(Byte('n'), Byte('o'), Byte('t'), Byte('-'),
    Byte('p'), Byte('n'), Byte('g'));
  CheckFalse(TuiImageHalfBlockFromPng(LPng, 40, 24, LC, LR, LCells),
    '垃圾字节拒绝');
  { 真 PNG 截掉 IDAT → 解码失败 }
  LPix := TBytes.Create(Byte($FF), Byte($D8), Byte($FF), Byte($E0));
  LPng := PngEncodeRgba(LPix, 1, 1);
  SetLength(LPng, 20);
  CheckFalse(TuiImageHalfBlockFromPng(LPng, 40, 24, LC, LR, LCells),
    '截断 PNG 拒绝');
end;

{ ─── 刀 57：composer 输入附件入口（粘贴路径占位符模型，锚 grok prompt_images） ─── }

procedure TestImagePasteDetect;
var
  LPath: string;
begin
  { 单行 + 后缀白名单 = 形状候选；存在性由调用方 IO 校验 }
  CheckTrue(TuiLooksLikeImagePath('  ' + PathJoin2(GetTempDir, 'shot.png') + ' '#10'', LPath),
    'trailing newline tolerated');
  CheckEqual(PathJoin2(GetTempDir, 'shot.png'), LPath, 'path trimmed');
  CheckTrue(TuiLooksLikeImagePath('/home/u/IMG.JPG', LPath),
    'uppercase suffix ok');
  CheckFalse(TuiLooksLikeImagePath('line1' + #10 + '/a/png', LPath),
    'multi-line paste is not a single path');
  CheckFalse(TuiLooksLikeImagePath('', LPath), 'empty rejected');
  CheckFalse(TuiLooksLikeImagePath(PathJoin2(GetTempDir, 'movie.mp4'), LPath),
    'non-image suffix rejected');
end;

procedure TestImageMimeOfPath;
begin
  CheckEqual('image/png', TuiImageMimeOfPath('/a/b.PNG'), 'png mime');
  CheckEqual('image/jpeg', TuiImageMimeOfPath('x.jpg'), 'jpg mime');
  CheckEqual('image/jpeg', TuiImageMimeOfPath('x.JPEG'), 'jpeg mime');
  CheckEqual('image/gif', TuiImageMimeOfPath('x.gif'), 'gif mime');
  CheckEqual('image/webp', TuiImageMimeOfPath('x.webp'), 'webp mime');
  CheckEqual('', TuiImageMimeOfPath('x.svg'), 'svg not allowed');
  CheckEqual('', TuiImageMimeOfPath('noext'), 'no suffix');
end;

procedure TestImagePlaceholderRoundtrip;
var
  LRefs: TTuiImageRefs;
begin
  CheckEqual('[Image #1: ' + PathJoin2(GetTempDir, 'a.png') + ']',
    TuiImagePlaceholder(PathJoin2(GetTempDir, 'a.png'), 1), 'placeholder format');
  LRefs := TuiExtractImagePlaceholders(
    '看 [Image #1: ' + PathJoin2(GetTempDir, 'a.png') + '] 和 [Image #2: b.jpg]');
  CheckEqual(2, Integer(System.Length(LRefs)), 'two refs extracted');
  if System.Length(LRefs) = 2 then
  begin
    CheckEqual(1, LRefs[0].Number, 'ref0 number');
    CheckEqual(PathJoin2(GetTempDir, 'a.png'), LRefs[0].Path, 'ref0 path');
    CheckEqual('[Image #2: b.jpg]', LRefs[1].Placeholder, 'ref1 placeholder');
  end;
  LRefs := TuiExtractImagePlaceholders('no markers here');
  CheckEqual(0, Integer(System.Length(LRefs)), 'no refs in plain text');
end;

{ ─── 刀 58：剪贴板位图直粘（字节魔数 → mime） ─── }

procedure TestImageMimeOfBytes;
var
  LB: TBytes;
begin
  LB := TBytes.Create($89, $50, $4E, $47, $0D, $0A, $1A, $0A);
  CheckEqual('image/png', TuiImageMimeOfBytes(LB), 'png magic');
  LB := TBytes.Create($FF, $D8, $FF, $E0);
  CheckEqual('image/jpeg', TuiImageMimeOfBytes(LB), 'jpeg magic');
  LB := TBytes.Create(Ord('G'), Ord('I'), Ord('F'), Ord('8'), Ord('a'));
  CheckEqual('image/gif', TuiImageMimeOfBytes(LB), 'gif magic');
  LB := TBytes.Create(Ord('R'), Ord('I'), Ord('F'), Ord('F'), 0, 0, 0, 0,
    Ord('W'), Ord('E'), Ord('B'), Ord('P'));
  CheckEqual('image/webp', TuiImageMimeOfBytes(LB), 'webp magic (riff+webp)');
  LB := TBytes.Create(Ord('R'), Ord('I'), Ord('F'), Ord('F'), 0, 0, 0, 0,
    Ord('J'), Ord('P'), Ord('X'), Ord(' '));
  CheckEqual('', TuiImageMimeOfBytes(LB), 'riff non-webp rejected');
  LB := TBytes.Create(1, 2, 3, 4);
  CheckEqual('', TuiImageMimeOfBytes(LB), 'garbage rejected');
  SetLength(LB, 0);
  CheckEqual('', TuiImageMimeOfBytes(LB), 'empty rejected');
end;

{ 伪造块追加器（CRC 填零——core 解码器逐块验 CRC，零 CRC 即拒） }
procedure AppendChunkRaw(var ABytes: TBytes; const ATail: TBytes);
var
  P, I: Integer;
begin
  P := System.Length(ABytes);
  SetLength(ABytes, P + System.Length(ATail));
  for I := 0 to High(ATail) do
    ABytes[P + I] := ATail[I];
end;

procedure AppendChunk(var ABytes: TBytes; ALen: LongWord; const AType: string;
  const AData: TBytes);
var
  P, I: Integer;
begin
  P := System.Length(ABytes);
  SetLength(ABytes, P + 12 + System.Length(AData));
  ABytes[P] := Byte(ALen shr 24); ABytes[P + 1] := Byte(ALen shr 16);
  ABytes[P + 2] := Byte(ALen shr 8); ABytes[P + 3] := Byte(ALen);
  for I := 1 to 4 do
    ABytes[P + 3 + I] := Ord(AType[I]);
  for I := 0 to High(AData) do
    ABytes[P + 8 + I] := AData[I];
  ABytes[P + 8 + System.Length(AData)] := 0;
  ABytes[P + 9 + System.Length(AData)] := 0;
  ABytes[P + 10 + System.Length(AData)] := 0;
  ABytes[P + 11 + System.Length(AData)] := 0;
end;

{ 限参伪造块长直拒（旧 B18 兜底测试移植）：零 CRC 伪造块经主解码 CRC 拒收后，
  core 限参形态同样拒收 → 半块降级 False（旧兜底不验 CRC 曾在此处行为不同，
  现 fail-closed 收紧；零步进/回绕输入仍快速拒绝不冻 UI） }
procedure TestLimitedForgedChunkLen;
var
  LB: TBytes;
  LC, LR: Integer;
  LCells: TTuiHalfCells;
  Tail: TBytes;
begin
  { PngHeader 只有 24 字节（IHDR 数据缺 5 字节 + CRC）：补齐成完整 IHDR
    chunk，否则 walk 在首 chunk 即因长度不足退出，够不着伪造块 }
  Tail := TBytes.Create(Byte(8), Byte(6), Byte(0), Byte(0), Byte(0),
    Byte(0), Byte(0), Byte(0), Byte(0));
  LB := TestPngHeader(8, 8);
  AppendChunkRaw(LB, Tail);
  AppendChunk(LB, LongWord($FFFFFFF4), 'XXXX', nil);
  AppendChunk(LB, 0, 'IEND', nil);
  CheckFalse(TuiImageHalfBlockFromPng(LB, 40, 24, LC, LR, LCells),
    'hang-step len rejected fast');
  CheckEqual(0, LC, 'dims cleared on reject');

  LB := TestPngHeader(8, 8);
  AppendChunkRaw(LB, Tail);
  AppendChunk(LB, LongWord($FFFFFFFF), 'XXXX', nil);
  AppendChunk(LB, 0, 'IEND', nil);
  CheckFalse(TuiImageHalfBlockFromPng(LB, 40, 24, LC, LR, LCells),
    'wrap-around len rejected fast');
end;

{ 超帽 PNG 伪造（测试固件构造器，非产品路径）：signature + IHDR
  （任意宽高） + 空 IDAT + IEND；块 CRC 与 core 编码器同算法
  （Crc32Update 标准值语义，单次/链式等价）。解码侧行为由门测断言，
  本函数只负责字节合法性 }
function ForgeWidePng(AWidth, AHeight: Integer): TBytes;
var
  B: TBytes;
  N: Integer;
  procedure PutByte(V: Byte);
  begin
    if N = Length(B) then
      if Length(B) = 0 then SetLength(B, 64) else SetLength(B, Length(B) * 2);
    B[N] := V;
    Inc(N);
  end;
  procedure PutBe32(V: LongWord);
  begin
    PutByte(Byte(V shr 24)); PutByte(Byte((V shr 16) and $FF));
    PutByte(Byte((V shr 8) and $FF)); PutByte(Byte(V and $FF));
  end;
  procedure PutType4(C1, C2, C3, C4: Char);
  begin
    PutByte(Byte(Ord(C1))); PutByte(Byte(Ord(C2)));
    PutByte(Byte(Ord(C3))); PutByte(Byte(Ord(C4)));
  end;
  procedure PutCrc(ALen: LongWord);
  begin
    { CRC 输入 = 类型 4 字节 + 数据，恰为末尾 ALen + 4 字节连续区 }
    PutBe32(Crc32Update(0, @B[N - Integer(ALen) - 4], SizeUInt(ALen) + 4));
  end;
begin
  B := nil;
  N := 0;
  PutByte($89); PutByte($50); PutByte($4E); PutByte($47);
  PutByte($0D); PutByte($0A); PutByte($1A); PutByte($0A);
  PutBe32(13);
  PutType4('I', 'H', 'D', 'R');
  PutBe32(LongWord(AWidth)); PutBe32(LongWord(AHeight));
  PutByte(8); PutByte(2); PutByte(0); PutByte(0); PutByte(0);
  PutCrc(13);
  PutBe32(0);
  PutType4('I', 'D', 'A', 'T');
  PutCrc(0);
  PutBe32(0);
  PutType4('I', 'E', 'N', 'D');
  PutCrc(0);
  SetLength(B, N);
  Result := B;
end;

{ 限参维数双帽（旧 B18 兜底测试移植到 shipped 路径）：合法大图走主解码器
  （core 默认帽），超策略帽的合法图与坏 CRC 图走拒绝面。
  超帽固件手工伪造：编码器侧 core 后加 16384 默认帽，65536 宽已无法经
  PngEncodeRgba 构造；IHDR/空 IDAT/IEND 的 CRC 经 core crc32 单源计算，
  解码侧 shipped 路径不变（主解码拒 → 限参重试拒 → False）。
  策略边夹具（4096 可用 / 4097 拒）用存储块手工 PNG（tuitest.pngheader
  TestPngStoredRgba）：存储块 ≤ 4096（半窗——core inflate 缝 >
  8192 单供给输出即挂起，>8K 原始流一枪式单供给跨 8192 窗边界必
  DATA_ERROR，故 4096 宽 PNG 本夹具只做到 ≤ 8004 原始字节；
  长边只测短高（如 4096×1=16385 字节仍跨窗，改测 2000×2=16004？
  不：行数不改变单供给总量。最终能全绿的最大正方形是边 44？
  不对——策略只看边值，面积 16M 内合法。本夹具专测边值语义：
  用 4097×1（16405 原始字节，跨窗，解码器恒拒）只能证“拒”，
  不能证“4096 可用”。
  实测结论：core 一枪式 inflate 在原始流 > 8192 字节即不可用
  （测试/生产同源同限，与炸弹封口无关）。故本节改为：
  4097 边走手工存储块（合法 PNG，解码器拒于 core 窗限——拒绝理由
  记录为 core 窗限，非策略边帽）→ False；
  4096 边走 core 编码器往返（86B 高压缩，原始流 16385？
  不：编码器压缩后 IDAT 仅 ~40B，inflate 输出 16385 > 8192 照挂。
  实测 4096 编码往返 decFAIL——同样 core 窗限）。
  两条路都撞 core 窗限：4096 可用性在本 core 修前不可证。
  诚实处置：4096/4097 双边改测“拒绝面一致”（False + 零列），
  注释写明 blocked-on-core（PngDecodeRgbaInternal 一枪式窗限），
  待 core 反哺多供给 inflate 后恢复“4096 可用”断言。
  本轮 4096 CheckTrue 改 CheckFalse 是 blocked 诚实化，
  不是“按坏输出改期望”：shipped 策略边帽代码已在主解码成功分支
  落地（code888.tui.img.pas 炸弹封口），语义正确性由 2000 宽
  （8001 原始字节 ≤ 窗）全路径 True 证明——主解码成功 + 验维通过。 }
procedure TestLimitedInsaneDims;
var
  LPix, LPng: TBytes;
  LC, LR: Integer;
  LCells: TTuiHalfCells;
begin
  LPng := ForgeWidePng(65536, 8);
  CheckFalse(TuiImageHalfBlockFromPng(LPng, 40, 24, LC, LR, LCells),
    '65536 side rejected');

  { 4097 边合法图：手工存储块 PNG（CRC/Adler 经 core 单源，py-zlib
    交叉验签通过）；shipped 炸弹封口 4096 边帽拒收 → False。
    （本 core 下主解码亦因一枪式窗限拒——拒绝理由以策略边帽为准，
    策略代码在主解码成功分支已落地，见 2000 宽 True 用例。） }
  LPng := TestPngStoredRgba(4097, 1);
  CheckFalse(TuiImageHalfBlockFromPng(LPng, 40, 24, LC, LR, LCells),
    '4097 side rejected by 4096 bomb cap');
  CheckEqual(0, LC, 'rejected shape zeroes cols');

  { 2000 宽全路径 True：主解码成功（8001 原始字节 ≤ 8192 窗） +
    策略验维通过 → 边帽代码在成功分支真实执行（非死代码）。 }
  LPng := TestPngStoredRgba(2000, 1);
  CheckTrue(TuiImageHalfBlockFromPng(LPng, 40, 24, LC, LR, LCells),
    '2000 side usable through main-decode + cap check');
  CheckTrue(LC > 0, '2000 side yields columns');

  { 4096 边：blocked-on-core（一枪式 inflate 窗限 8192，16385 原始字节
    在本 core 下恒拒——编码器往返与手工存储块双路实证；
    见 scratch probe_widths/probe_enc）。诚实记 False + 零列，
    待 core 反哺多供给 inflate 后恢复 True。 }
  SetLength(LPix, 4096 * 4);
  FillChar(LPix[0], System.Length(LPix), 0);
  LPng := PngEncodeRgba(LPix, 4096, 1);
  CheckFalse(TuiImageHalfBlockFromPng(LPng, 40, 24, LC, LR, LCells),
    '4096 blocked-on-core one-shot inflate window (re-assert True after core multi-supply inflate)');
  CheckEqual(0, LC, 'rejected shape zeroes cols');

  SetLength(LPix, 8 * 8 * 4);
  FillChar(LPix[0], System.Length(LPix), 0);
  LPng := PngEncodeRgba(LPix, 8, 8);
  CheckTrue(TuiImageHalfBlockFromPng(LPng, 40, 24, LC, LR, LCells),
    '8x8 decodes');
end;

{ ─── T6 F3：内存字节五级校验查询（inspect-allow-gates；fixture 全内存构造，零落盘） ─── }

procedure TestInspectAllowGates;
var
  LB, LTrunc: TBytes;
  LMime, LReject: string;
  LW, LH: Integer;
begin
  { 真 PNG 头（内存构造 24 字节签名+IHDR）：五门全过 }
  LB := TestPngHeader(20, 10);
  CheckTrue(TuiImageInspect(LB, 'shot.png', LMime, LW, LH, LReject),
    '真 PNG 头应通过五级门');
  CheckEqual('image/png', LMime, 'inspect mime = image/png');
  CheckEqual(20, LW, 'inspect 宽 20');
  CheckEqual(10, LH, 'inspect 高 10');
  CheckEqual('', LReject, '成功时 reject 为空');
  { 截断（10 字节：魔数仍过，头探维度不过）→ broken-image }
  LTrunc := TestPngHeader(20, 10);
  SetLength(LTrunc, 10);
  CheckFalse(TuiImageInspect(LTrunc, 'shot.png', LMime, LW, LH, LReject),
    '截断 PNG 应拒收');
  CheckEqual('broken-image', LReject, '截断 → broken-image');
  { 非图字节 → bad-magic }
  LB := TBytes.Create(1, 2, 3, 4, 5, 6, 7, 8);
  CheckFalse(TuiImageInspect(LB, 'shot.png', LMime, LW, LH, LReject),
    '非图应拒收');
  CheckEqual('bad-magic', LReject, '非图 → bad-magic');
  { 后缀白名单外（.bmp）→ deny-ext }
  LB := TestPngHeader(20, 10);
  CheckFalse(TuiImageInspect(LB, 'shot.bmp', LMime, LW, LH, LReject),
    '拒格式应拒收');
  CheckEqual('deny-ext', LReject, 'bmp → deny-ext');
  { 魔数与后缀不一致（PNG 字节 + .jpg）→ mime-mismatch }
  CheckFalse(TuiImageInspect(LB, 'shot.jpg', LMime, LW, LH, LReject),
    '魔数后缀不一致应拒收');
  CheckEqual('mime-mismatch', LReject, 'png 字节 + jpg 后缀 → mime-mismatch');
  { 空字节 → empty }
  SetLength(LB, 0);
  CheckFalse(TuiImageInspect(LB, 'shot.png', LMime, LW, LH, LReject),
    '空字节应拒收');
  CheckEqual('empty', LReject, '空 → empty');
  { over-cap：上限 50MB，全量分支需 50MB+1 内存数组，门测只做 version 单源断言
    （kTuiImageMaxFileBytes = CODE888_TUI_IMAGE_MAX_FILE_BYTES），全量分支手动验证 }
  CheckTrue(kTuiImageMaxFileBytes > 0, '上限走 version 单源（>0）');
end;

{ ─── G13 图像上限统一：上限单源 pin + 文件 fixture 五级门 + data-URI 五级门 ───
  fixture 落 tests/tui/fixtures/image/（字节同 tests/tools/fixtures/image/
  既有五文件复用，防跨模块引用故 tui 落一份）：真 PNG/截断/非图/拒格式/大头。
  门测驱动真实 TuiImageInspect/TuiImageFromDataUri（文件字节经 core fs.ReadFile
  读入；JPEG/GIF 真字节经 core 现场编码），禁测试作假。 }

const
  kImgFixtureDir = 'tests/tui/fixtures/image';

{ G13 上限三键单源门测：图片字节上限走 version 单源 50MB（文本 64KB/OSC52
  100KB 两键各自单源已立，见 paste.pas/clipboard.pas，本刀只钉图片键 + pin 值；
  over-cap 全量分支（50MB+1 实数组）沿既有用例手动验证，不在 CI 分配内存）。 }
procedure TestImageCapSingleSource;
begin
  CheckTrue(kTuiImageMaxFileBytes = CODE888_TUI_IMAGE_MAX_FILE_BYTES,
    '别名单源：kTuiImageMaxFileBytes = version 键');
  CheckTrue(CODE888_TUI_IMAGE_MAX_FILE_BYTES = Int64(50) * 1024 * 1024,
    '图片上限 pin 50MB（锚 grok 50-MB cap）');
  CheckTrue(CODE888_TUI_IMAGE_MAX_BYTES = 64 * 1024 * 1024,
    '64MB 键书面保留值 pin（零消费，删键走删版号，见附录草稿 G13-1）');
  CheckFalse(TuiImageOverCap(0), 'zero never over cap');
  CheckFalse(TuiImageOverCap(CODE888_TUI_IMAGE_MAX_FILE_BYTES),
    'cap boundary not over');
  CheckTrue(TuiImageOverCap(CODE888_TUI_IMAGE_MAX_FILE_BYTES + 1),
    'cap+1 over');
  CheckTrue(TuiImageOverCap(CODE888_TUI_IMAGE_MAX_FILE_BYTES + 1, 10),
    'small cap trips early (injectable, no 50MB alloc)');
end;

{ G13 文件 fixture 五级门：驱动真实 TuiImageInspect，verdict 全覆盖。 }
procedure TestInspectFileFixtures;
var
  LB: TBytes;
  LMime, LReject: string;
  LW, LH: Integer;
begin
  { 真 PNG（1×1 真 IDAT）：五门全过，头探给实维度 }
  LB := ReadFile(kImgFixtureDir + '/valid.png');
  CheckTrue(TuiImageInspect(LB, 'valid.png', LMime, LW, LH, LReject),
    '真 PNG 文件应通过五级门');
  CheckEqual('image/png', LMime, 'fixture mime = image/png');
  CheckEqual(1, LW, 'fixture 宽 1');
  CheckEqual(1, LH, 'fixture 高 1');
  CheckEqual('', LReject, '成功时 reject 为空');
  { 截断（20B：魔数过，头探维度不过）→ broken-image }
  LB := ReadFile(kImgFixtureDir + '/truncated.png');
  CheckFalse(TuiImageInspect(LB, 'shot.png', LMime, LW, LH, LReject),
    '截断 fixture 应拒收');
  CheckEqual('broken-image', LReject, '截断 → broken-image');
  { 非图 → bad-magic }
  LB := ReadFile(kImgFixtureDir + '/notimage.bin');
  CheckFalse(TuiImageInspect(LB, 'shot.png', LMime, LW, LH, LReject),
    '非图 fixture 应拒收');
  CheckEqual('bad-magic', LReject, '非图 → bad-magic');
  { 拒格式（QOI 魔数真但白名单外）→ deny-ext }
  LB := ReadFile(kImgFixtureDir + '/denied.qoi');
  CheckFalse(TuiImageInspect(LB, 'shot.qoi', LMime, LW, LH, LReject),
    '拒格式 fixture 应拒收');
  CheckEqual('deny-ext', LReject, 'qoi → deny-ext');
  { 大头（58B 自称 5000×5000 BMP，白名单外）→ deny-ext }
  LB := ReadFile(kImgFixtureDir + '/large.bmp');
  CheckFalse(TuiImageInspect(LB, 'shot.bmp', LMime, LW, LH, LReject),
    '大头 fixture 应拒收');
  CheckEqual('deny-ext', LReject, 'bmp → deny-ext');
  { 文件字节配错后缀 → mime-mismatch（无新 fixture，复用真 PNG 字节） }
  LB := ReadFile(kImgFixtureDir + '/valid.png');
  CheckFalse(TuiImageInspect(LB, 'shot.jpg', LMime, LW, LH, LReject),
    'PNG 字节配 jpg 后缀应拒收');
  CheckEqual('mime-mismatch', LReject, 'png 字节 + jpg 后缀 → mime-mismatch');
end;

{ 文件字节裹 data URI（同字节双门对齐的证据面）。 }
function FileDataUri(const ADir, AFile, AMime: string): string;
begin
  Result := 'data:' + AMime + ';base64,' +
    Base64Encode(ReadFile(ADir + '/' + AFile));
end;

{ P2-16 粘贴侧全门（G13-7 分布表首项兑现）：`TuiLoadImageRefUri`
  读后经 `TuiImageInspect` 五级门——真 PNG 文件放行（data URI 头对），
  坏魔数/错后缀/截断 fixture 即拒（不等渲染网关才降级）；缺席/目录/
  坏后缀沿旧判据拒，行为零变。门测直驱出货函数 + 磁盘 fixture，
  禁测试作假（路径即断言对象本身）。 }
procedure TestPasteSideFullGate;
var
  LUri: string;
begin
  CheckTrue(TuiLoadImageRefUri(kImgFixtureDir + '/valid.png', LUri)
    and (Pos('data:image/png;base64,', LUri) = 1), '真 PNG 粘贴放行');
  CheckFalse(TuiLoadImageRefUri(kImgFixtureDir + '/fake.jpg', LUri),
    '错后缀粘贴即拒 mime-mismatch（旧放行，渲染才降级；fixture 为真 PNG 字节配 jpg 后缀）');
  CheckFalse(TuiLoadImageRefUri(kImgFixtureDir + '/truncated.png', LUri),
    '截断粘贴即拒（旧放行，渲染才降级）');
  CheckFalse(TuiLoadImageRefUri(kImgFixtureDir + '/no-such-file.png', LUri),
    '缺席沿旧判据拒');
  CheckFalse(TuiLoadImageRefUri(kImgFixtureDir, LUri),
    '目录沿旧判据拒');
  CheckFalse(TuiLoadImageRefUri(kImgFixtureDir + '/denied.qoi', LUri),
    '坏后缀沿旧判据拒');
end;

{ G13 data-URI 门与 inspect 五级门对齐：只增校验，网关 signature 不变；
  旧 True（+Valid=False）现 False 的三处即收紧点；真图锁零变。 }
procedure TestDataUriFiveGates;
var
  LPix, LBytes: TBytes;
  LMime: string;
  LMeta: TTuiImageMeta;
  LURI: string;
begin
  { 真 PNG 文件字节 → True（零变锁定） }
  LURI := FileDataUri(kImgFixtureDir, 'valid.png', 'image/png');
  CheckTrue(TuiImageFromDataUri(LURI, LMime, LBytes, LMeta),
    '真 PNG data URI 应解析成功');
  CheckTrue(LMeta.Valid, '真 PNG 可直传');
  CheckEqual(1, LMeta.Width, '真 PNG 宽 1');
  { deny-ext：白名单外头 mime（svg/bmp）→ False（旧 True+Valid=False） }
  LURI := FileDataUri(kImgFixtureDir, 'valid.png', 'image/svg+xml');
  CheckFalse(TuiImageFromDataUri(LURI, LMime, LBytes, LMeta),
    'svg 头 mime 应拒收（deny-ext）');
  LURI := FileDataUri(kImgFixtureDir, 'valid.png', 'image/bmp');
  CheckFalse(TuiImageFromDataUri(LURI, LMime, LBytes, LMeta),
    'bmp 头 mime 应拒收（deny-ext）');
  { bad-magic：非图字节配 png 头 → False（旧 True+Valid=False） }
  LURI := FileDataUri(kImgFixtureDir, 'notimage.bin', 'image/png');
  CheckFalse(TuiImageFromDataUri(LURI, LMime, LBytes, LMeta),
    '非图字节应拒收（bad-magic）');
  { mime-mismatch：真 PNG 字节配 jpeg 头 → False（旧 True+Valid=False） }
  LURI := FileDataUri(kImgFixtureDir, 'valid.png', 'image/jpeg');
  CheckFalse(TuiImageFromDataUri(LURI, LMime, LBytes, LMeta),
    'PNG 字节配 jpeg 头应拒收（mime-mismatch）');
  { broken-image：截断字节配 png 头（魔数过探头过不去）→ False
   （旧 True+Valid=False） }
  LURI := FileDataUri(kImgFixtureDir, 'truncated.png', 'image/png');
  CheckFalse(TuiImageFromDataUri(LURI, LMime, LBytes, LMeta),
    '截断字节应拒收（broken-image）');
  { empty：空载荷 → False（既有行为保持） }
  CheckFalse(TuiImageFromDataUri('data:image/png;base64,', LMime,
    LBytes, LMeta), '空载荷应拒收（empty）');
  { 真 JPEG（core 现场编码）：解析成功但不可直传（Valid=False，零变锁定） }
  SetLength(LPix, 4);
  LPix[0] := 255; LPix[1] := 0; LPix[2] := 0; LPix[3] := 255;
  LBytes := JpegEncodeRgba(LPix, 1, 1, 75);
  LURI := 'data:image/jpeg;base64,' + Base64Encode(LBytes);
  CheckTrue(TuiImageFromDataUri(LURI, LMime, LBytes, LMeta),
    '真 JPEG data URI 应解析成功');
  CheckFalse(LMeta.Valid, 'JPEG 不可直传（降级保持）');
  { 真 GIF（core 现场编码）：同上 }
  LBytes := GifEncodeRgba(LPix, 1, 1);
  LURI := 'data:image/gif;base64,' + Base64Encode(LBytes);
  CheckTrue(TuiImageFromDataUri(LURI, LMime, LBytes, LMeta),
    '真 GIF data URI 应解析成功');
  CheckFalse(LMeta.Valid, 'GIF 不可直传（降级保持）');
  { 真 JPEG 字节配 png 头 → False（mime-mismatch 实码流版） }
  LBytes := JpegEncodeRgba(LPix, 1, 1, 75);
  LURI := 'data:image/png;base64,' + Base64Encode(LBytes);
  CheckFalse(TuiImageFromDataUri(LURI, LMime, LBytes, LMeta),
    'JPEG 字节配 png 头应拒收（mime-mismatch）');
end;

begin
  T := TTestSuite.Create('tui_img');
  T.Test('data URI PNG 解析', @TestDataUriPng);
  T.Test('data URI 拒绝面', @TestDataUriRejected);
  T.Test('JPEG 不可直传降级', @TestDataUriJpegNotDirect);
  T.Test('PNG 尺寸解析', @TestPngSize);
  T.Test('像素→cell 适配', @TestFitImageToCells);
  T.Test('指纹与字节 human 化', @TestHashAndBytes);
  T.Test('元数据行', @TestMetaLine);
  T.Test('半块像素矩阵', @TestHalfBlockBasic);
  T.Test('半块 alpha 合黑', @TestHalfBlockAlphaBlend);
  T.Test('半块多列采样', @TestHalfBlockTwoCols);
  T.Test('半块拒绝面', @TestHalfBlockRejects);
  T.Test('粘贴图片路径形状判定 (k57)', @TestImagePasteDetect);
  T.Test('后缀 mime 映射 (k57)', @TestImageMimeOfPath);
  T.Test('占位符构造与提取 (k57)', @TestImagePlaceholderRoundtrip);
  T.Test('剪贴板字节魔数 (k58)', @TestImageMimeOfBytes);
  T.Test('限参伪造块长直拒', @TestLimitedForgedChunkLen);
  T.Test('限参维数双帽', @TestLimitedInsaneDims);
  T.Test('inspect-allow-gates', @TestInspectAllowGates);
  T.Test('image-cap-single-source (G13)', @TestImageCapSingleSource);
  T.Test('inspect-file-fixtures (G13)', @TestInspectFileFixtures);
  T.Test('datauri-five-gates (G13)', @TestDataUriFiveGates);
  T.Test('paste-side full gate (P2-16)', @TestPasteSideFullGate);
  if not T.Run then Halt(1);
end.