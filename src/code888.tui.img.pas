unit code888.tui.img;

{**
 * 刀 23 — 消息流图片渲染面的纯函数底座（data URI 解析 / PNG 尺寸 /
 * 像素→cell 适配 / 指纹哈希）。零 IO、零状态，可单测。
 *
 * 数据模型：pkImage.ImageRef 携带 data URI（`data:image/png;base64,…`），
 * 对齐 opencode attachment.url；渲染面把解码字节经 core
 * `PlaceImageEncoded`（kitty f=100 直传，终端自解码）挂到消息流占位块。
 * 尺寸适配锚 grok-build `fit_image_to_cells`（cell 宽高比 0.5）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base;

const
  { 消息流图片块最大占位列/行（对齐 grok 图片块：宽 ≤ 40 列 ≈ 半屏，
    高 ≤ 24 行 ≈ 1/3 屏，防超高截图撑爆视口） }
  kTuiImageMaxCols = 40;
  kTuiImageMaxRows = 24;

  { 降级元数据行文案（锚 grok metadata fallback：Format/Dimensions/Size） }
  kTuiImageMetaLine = '🖼 %s %s (%s)';

type
  { 图片元数据（解码后；渲染/降级共用） }
  TTuiImageMeta = record
    Valid: Boolean;    { data URI 解析成功 + 是已知可直传格式 }
    Mime: string;      { 小写 mime，如 'image/png' }
    Width: Integer;    { 像素宽；未知 0 }
    Height: Integer;   { 像素高；未知 0 }
    ByteLen: Integer;  { 解码后字节数 }
    Hash: QWord;       { FNV-1a 64 指纹（同一图数据 → 同 key，core slot 去重语义） }
  end;

{ 解析 data URI → 解码字节 + 元数据。
  ARef 形如 `data:image/png;base64,<b64>`；前缀不匹配 / base64 非法 /
  超长（> 64MB）→ False。ABytes 归调用方所有。 }
function TuiImageFromDataUri(const ARef: string; out AMime: string;
  out ABytes: TBytes; out AMeta: TTuiImageMeta): Boolean;

{ PNG 尺寸：IHDR 第 16/20 字节（大端）。非 PNG 签名或不足 24 字节 → False。
  渲染面只认 PNG（kitty f=100 直传）；其余格式降级文本。 }
function TuiPngSize(const ABytes: TBytes; out AW, AH: Integer): Boolean;

{ 像素 → cell 占位尺寸（锚 grok fit_image_to_cells：cell 宽高比 0.5——
  先按最大列适配，行超限再按最大行收窄；非法输入退化 1×1）。
  返回 False = 输入非法（宽/高 ≤ 0）。 }
function TuiFitImageToCells(AImgW, AImgH, AMaxCols, AMaxRows: Integer;
  out ACols, ARows: Integer): Boolean;

{ FNV-1a 64 指纹；空数据返回 0 }
function TuiImageHash64(const ABytes: TBytes): QWord;

{ 字节数 human 化（grok format_bytes：B / KB / MB，保留 1 位小数） }
function TuiFormatBytes(const AByteCount: Integer): string;

{ 降级/占位首行元数据文本（锚 grok metadata fallback 一行式：
  `🖼 PNG 640×480 (12.3 KB)`）。mime 显示去掉 image/ 前缀并大写。 }
function TuiImageMetaLine(const AMime: string; AWidth, AHeight,
  AByteLen: Integer): string;

implementation

uses
  nextpas.core.encoding,
  nextpas.core.exception,
  nextpas.core.text.conv,
  nextpas.core.text.format;

function TuiImageMetaLine(const AMime: string; AWidth, AHeight,
  AByteLen: Integer): string;
var
  LLabel: string;
  LDim: string;
begin
  LLabel := UpperCase(AMime);
  { 'IMAGE/PNG' → 'PNG' }
  if System.Copy(LLabel, 1, 6) = 'IMAGE/' then
    System.Delete(LLabel, 1, 6);
  if (AWidth > 0) and (AHeight > 0) then
    LDim := IntToStr(AWidth) + '×' + IntToStr(AHeight)
  else
    LDim := '?';
  Result := TextFormat(kTuiImageMetaLine, [LLabel, LDim, TuiFormatBytes(AByteLen)]);
end;

function TuiPngSize(const ABytes: TBytes; out AW, AH: Integer): Boolean;
const
  PngSig: array[0..7] of Byte = ($89, $50, $4E, $47, $0D, $0A, $1A, $0A);
var
  I: Integer;
begin
  AW := 0;
  AH := 0;
  Result := False;
  if System.Length(ABytes) < 24 then
    Exit;
  for I := 0 to 7 do
    if ABytes[I] <> PngSig[I] then
      Exit;
  { IHDR：偏移 8 长度、12 'IHDR'、16 宽、20 高（大端） }
  if (ABytes[12] <> Byte('I')) or (ABytes[13] <> Byte('H')) or
     (ABytes[14] <> Byte('D')) or (ABytes[15] <> Byte('R')) then
    Exit;
  AW := (ABytes[16] shl 24) or (ABytes[17] shl 16) or
        (ABytes[18] shl 8) or ABytes[19];
  AH := (ABytes[20] shl 24) or (ABytes[21] shl 16) or
        (ABytes[22] shl 8) or ABytes[23];
  Result := (AW > 0) and (AH > 0);
end;

function TuiImageHash64(const ABytes: TBytes): QWord;
const
  FNVOffset: QWord = QWord($CBF29CE484222325);
  FNVPrim: QWord = QWord($100000001B3);
var
  I: Integer;
begin
  Result := FNVOffset;
  for I := 0 to System.Length(ABytes) - 1 do
  begin
    Result := Result xor ABytes[I];
    Result := Result * FNVPrim;
  end;
end;

function TuiFormatBytes(const AByteCount: Integer): string;
var
  B: Double;
begin
  if AByteCount < 1024 then
    Result := IntToStr(AByteCount) + ' B'
  else if AByteCount < 1024 * 1024 then
  begin
    B := AByteCount / 1024.0;
    Result := FloatToStrF(B, 1) + ' KB';
  end
  else
  begin
    B := AByteCount / (1024.0 * 1024.0);
    Result := FloatToStrF(B, 1) + ' MB';
  end;
end;

function TuiImageFromDataUri(const ARef: string; out AMime: string;
  out ABytes: TBytes; out AMeta: TTuiImageMeta): Boolean;
const
  kMaxImageBytes = 64 * 1024 * 1024;
  kPrefix = 'data:';
var
  LSemi, LComma: Integer;
  LHead, LEnc: string;
  LBytes: TBytes;
  LW, LH: Integer;
begin
  AMime := '';
  ABytes := nil;
  AMeta := Default(TTuiImageMeta);
  Result := False;

  if System.Copy(ARef, 1, System.Length(kPrefix)) <> kPrefix then
    Exit;
  LSemi := System.Pos(';', ARef);
  LComma := System.Pos(',', ARef);
  { data:image/png;base64,<b64> —— 要求 mime 段以 image/ 开头、
    编码段为 base64（大小写宽松）、逗号在分号后 }
  if (LSemi < 1) or (LComma < LSemi) then
    Exit;
  LHead := System.Copy(ARef, System.Length(kPrefix) + 1, LSemi - System.Length(kPrefix) - 1);
  if System.Copy(LHead, 1, 6) <> 'image/' then
    Exit;
  LEnc := System.Copy(ARef, LSemi + 1, LComma - LSemi - 1);
  if not ((LEnc = 'base64') or (LEnc = 'BASE64')) then
    Exit;

  LBytes := nil;
  try
    LBytes := Base64Decode(System.Copy(ARef, LComma + 1,
      System.Length(ARef) - LComma));
  except
    on E: EConvertError do
      { 非法 base64（外来 data URI 可能损坏）→ 安全拒绝，不抛 }
      LBytes := nil;
  end;
  if System.Length(LBytes) = 0 then
    Exit;
  if System.Length(LBytes) > kMaxImageBytes then
    Exit;

  AMime := LowerCase(LHead);
  AMeta.Mime := AMime;
  AMeta.ByteLen := System.Length(LBytes);
  AMeta.Hash := TuiImageHash64(LBytes);
  { 只有 PNG 能 kitty f=100 直传；其余格式 → 元数据降级（Valid=False 时
    Width/Height 可能仍由降级路径用；统一在此解析） }
  if AMime = 'image/png' then
  begin
    if TuiPngSize(LBytes, LW, LH) then
    begin
      AMeta.Width := LW;
      AMeta.Height := LH;
    end;
    AMeta.Valid := AMeta.Width > 0;
  end;
  ABytes := LBytes;
  Result := True;
end;

function TuiFitImageToCells(AImgW, AImgH, AMaxCols, AMaxRows: Integer;
  out ACols, ARows: Integer): Boolean;
const
  { 终端 cell 宽高比（宽/高）：等宽字体典型 8×16 → 0.5。像素空间换算
    cell 空间除以该比值，保证 1:1 图视觉为正方形。锚 grok fit_image_to_cells。 }
  CellAspect: Double = 0.5;
var
  LColsPerRow, LRowsW, LColsH: Double;
begin
  ACols := 1;
  ARows := 1;
  if (AImgW <= 0) or (AImgH <= 0) or (AMaxCols <= 0) or (AMaxRows <= 0) then
    Exit(False);
  LColsPerRow := (AImgW / AImgH) / CellAspect;
  { 先按宽适配 }
  LRowsW := AMaxCols / LColsPerRow;
  if LRowsW <= AMaxRows then
  begin
    ACols := AMaxCols;
    if Round(LRowsW) < 1 then
      ARows := 1
    else
      ARows := Round(LRowsW);
    Exit(True);
  end;
  { 行超限 → 按最大行收窄 }
  LColsH := AMaxRows * LColsPerRow;
  if Round(LColsH) < 1 then
    ACols := 1
  else
    ACols := Round(LColsH);
  ARows := AMaxRows;
  if ACols > AMaxCols then
    ACols := AMaxCols;
  Result := True;
end;

end.