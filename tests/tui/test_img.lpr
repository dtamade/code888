{ 刀 23 门测：消息流图片底座（code888.tui.img）——data URI 解析 /
  PNG 尺寸 / 像素→cell 适配（锚 grok fit_image_to_cells）/ FNV 指纹 /
  字节数 human 化 / 元数据行。纯函数，构造字节断言。 }
program test_img;
{$mode objfpc}{$H+}
uses
  nextpas.core.test,
  nextpas.core.encoding,
  nextpas.core.base,
  code888.tui.img;

var
  T: TTestSuite;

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
  LB := PngHeader(20, 10);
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
  LB: TBytes;
  LMime: string;
  LMeta: TTuiImageMeta;
  LURI: string;
begin
  { JPEG：解析成功（元数据可读）但不可 kitty 直传（Valid=False）——降级 }
  LB := TBytes.Create(Byte($FF), Byte($D8), Byte($FF), Byte($E0));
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
  LB := PngHeader(640, 480);
  CheckTrue(TuiPngSize(LB, LW, LH), 'PNG 头尺寸解析成功');
  CheckEqual(640, LW, '宽 640');
  CheckEqual(480, LH, '高 480');
  LB := TBytes.Create(1, 2, 3, 4, 5, 6, 7, 8, 0, 0, 0, 0, 0, 0, 0, 0,
    0, 0, 0, 0, 0, 0, 0, 0);
  CheckFalse(TuiPngSize(LB, LW, LH), '非 PNG 签名应拒绝');
  SetLength(LB, 10);
  CheckFalse(TuiPngSize(LB, LW, LH), '不足长度应拒绝');
  LB := PngHeader(0, 10);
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
begin
  LB := TBytes.Create(1, 2, 3, 4, 5);
  LHash1 := TuiImageHash64(LB);
  LHash2 := TuiImageHash64(LB);
  CheckTrue(LHash1 = LHash2, '同数据指纹稳定');
  CheckTrue(LHash1 <> TuiImageHash64(TBytes.Create(1, 2, 3, 4, 6)),
    '不同数据指纹不同');
  CheckEqual(QWord(QWord($CBF29CE484222325)), QWord(TuiImageHash64(nil)),
    '空数据指纹 = FNV offset basis');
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

begin
  T := TTestSuite.Create('tui_img');
  T.Test('data URI PNG 解析', @TestDataUriPng);
  T.Test('data URI 拒绝面', @TestDataUriRejected);
  T.Test('JPEG 不可直传降级', @TestDataUriJpegNotDirect);
  T.Test('PNG 尺寸解析', @TestPngSize);
  T.Test('像素→cell 适配', @TestFitImageToCells);
  T.Test('指纹与字节 human 化', @TestHashAndBytes);
  T.Test('元数据行', @TestMetaLine);
  if not T.Run then Halt(1);
end.