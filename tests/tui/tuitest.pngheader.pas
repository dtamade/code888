{ 最小 PNG 头（签名 + IHDR 宽高）：TUI 图片门测共享夹具。 }
unit tuitest.pngheader;

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

function TestPngHeader(AWidth, AHeight: Integer): TBytes;
{ 完整有效 PNG（RGBA，每行滤波 0 + 全零像素；zlib 存 slow 存储块手工组装，
  CRC 经 core crc32 单源、Adler 经 core adler32 单源）：不依赖 core 编码器
  往返，专测 shipped 炸弹封口策略（4096 边可用 / 4097 边拒）。 }

function TestPngStoredRgba(AWidth, AHeight: Integer): TBytes;

implementation

uses
  nextpas.core.checksum.crc32,
  nextpas.core.checksum.adler32;

{ 小端/大端写 helper（夹具内聚，不外泄）。 }

procedure AppendByte(var A: TBytes; AV: Byte);
var
  L: SizeInt;
begin
  L := System.Length(A);
  SetLength(A, L + 1);
  A[L] := AV;
end;

procedure AppendBe32(var A: TBytes; AV: LongWord);
begin
  AppendByte(A, Byte((AV shr 24) and $FF));
  AppendByte(A, Byte((AV shr 16) and $FF));
  AppendByte(A, Byte((AV shr 8) and $FF));
  AppendByte(A, Byte(AV and $FF));
end;

procedure AppendChunk(var A: TBytes; AType0, AType1, AType2, AType3: Char;
  const AData: TBytes);
var
  i: SizeInt;
  LContent: TBytes;
begin
  { CRC 只盖 type+data（不含长度场）：先组内容算 CRC，再落盘。 }
  SetLength(LContent, 4 + System.Length(AData));
  LContent[0] := Byte(AType0); LContent[1] := Byte(AType1);
  LContent[2] := Byte(AType2); LContent[3] := Byte(AType3);
  for i := 0 to System.High(AData) do
    LContent[4 + i] := AData[i];
  AppendBe32(A, LongWord(System.Length(AData)));
  for i := 0 to System.High(LContent) do
    AppendByte(A, LContent[i]);
  AppendBe32(A, Crc32OfBytes(LContent));
end;

function TestPngHeader(AWidth, AHeight: Integer): TBytes;
begin
  Result := nil;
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

function TestPngStoredRgba(AWidth, AHeight: Integer): TBytes;
var
  LIhdr, LRaw, LIdat, LEmpty: TBytes;
  LRowBytes, LOff, LTake: SizeInt;
  i: SizeInt;
begin
  Result := nil;
  if (AWidth <= 0) or (AHeight <= 0) then
    Exit;
  { 签名 }
  SetLength(Result, 8);
  Result[0] := $89; Result[1] := $50; Result[2] := $4E; Result[3] := $47;
  Result[4] := $0D; Result[5] := $0A; Result[6] := $1A; Result[7] := $0A;
  { IHDR：8 位 RGBA }
  SetLength(LIhdr, 13);
  LIhdr[0] := Byte((AWidth shr 24) and $FF); LIhdr[1] := Byte((AWidth shr 16) and $FF);
  LIhdr[2] := Byte((AWidth shr 8) and $FF); LIhdr[3] := Byte(AWidth and $FF);
  LIhdr[4] := Byte((AHeight shr 24) and $FF); LIhdr[5] := Byte((AHeight shr 16) and $FF);
  LIhdr[6] := Byte((AHeight shr 8) and $FF); LIhdr[7] := Byte(AHeight and $FF);
  LIhdr[8] := 8; LIhdr[9] := 6; LIhdr[10] := 0; LIhdr[11] := 0; LIhdr[12] := 0;
  AppendChunk(Result, 'I', 'H', 'D', 'R', LIhdr);
  { 原始流：每行 1 滤波字节 + 全零像素 }
  LRowBytes := SizeInt(AWidth) * 4 + 1;
  SetLength(LRaw, LRowBytes * SizeInt(AHeight));
  for i := 0 to System.High(LRaw) do
    LRaw[i] := 0;
  { zlib 流 = 头 + 存储块（块 ≤ 4096：core inflate 缝按 ≤8K 粒度内分块
    逐块喂 paszlib（C_INFLATE_CALL_CHUNK=8192），而供给余量 ≤ 剩余输出
    （aout>0 华盖路径）时内部 paszlib 停在 8192 窗边界报 DATA_ERROR——
    故存储块一律 ≤ 4096（半窗），4096 宽行（16385 字节）切 5 块
    实测通过；块数无上限，超宽行只多切块。BFINAL 只置末块。
    注意：LIdat 只装 zlib 流本身（头/块/Adler），IDAT chunk 帧由
    AppendChunk 统一加（长度/type/crc），此处不手写 chunk 头。 }
  LIdat := nil;
  AppendByte(LIdat, $78); AppendByte(LIdat, $01);
  LOff := 0;
  while LOff < System.Length(LRaw) do
  begin
    LTake := System.Length(LRaw) - LOff;
    if LTake > 4096 then
      LTake := 4096;
    if LOff + LTake >= System.Length(LRaw) then
      AppendByte(LIdat, $01)
    else
      AppendByte(LIdat, $00);
    AppendByte(LIdat, Byte(LTake and $FF));
    AppendByte(LIdat, Byte((LTake shr 8) and $FF));
    AppendByte(LIdat, Byte((not LTake) and $FF));
    AppendByte(LIdat, Byte(((not LTake) shr 8) and $FF));
    for i := 0 to LTake - 1 do
      AppendByte(LIdat, LRaw[LOff + i]);
    Inc(LOff, LTake);
  end;
  AppendBe32(LIdat, Adler32OfBytes(LRaw));
  AppendChunk(Result, 'I', 'D', 'A', 'T', LIdat);
  LEmpty := nil;
  AppendChunk(Result, 'I', 'E', 'N', 'D', LEmpty);
end;

end.