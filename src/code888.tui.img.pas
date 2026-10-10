unit code888.tui.img;

{**
 * 刀 23 — 消息流图片渲染面的纯函数底座（data URI 解析 / PNG 尺寸 /
 * 像素→cell 适配 / 指纹哈希）。零 IO、零状态，可单测。
 *
 * 数据模型：pkImage.ImageRef 携带 data URI（`data:image/png;base64,…`），
 * 对齐 opencode attachment.url；渲染面把解码字节经半块 ▀ 真彩直写挂到
 * 消息流占位块（kitty f=100 原生直传待 core P5 回接：TImageManager.Resolve
 * 上层队列，终端 EndFrame 侧消费）。
 * T6 决议保持：只读 CLIPBOARD 不碰 PRIMARY——PRIMARY 是 X11 中键选中即覆写
 * 的瞬态选择，误读会把框选文本当图片源；CLIPBOARD 才是显式复制语义。
 * kitty f=100 回接状态：core P5 前占位（本单元只产 data URI + 半块 cell，
 * 传输经 core TImageManager.Resolve；多格式解码/头探经 image.dispatch 单源）。
 * 尺寸适配锚 grok-build `fit_image_to_cells`（cell 宽高比 0.5）。
 *}

{$mode objfpc}{$H+}

interface

uses
  nextpas.core.base,
  code888.version;

const
  { 消息流图片块最大占位列/行（对齐 grok 图片块：宽 ≤ 40 列 ≈ 半屏，
    高 ≤ 24 行 ≈ 1/3 屏，防超高截图撑爆视口） }
  kTuiImageMaxCols = CODE888_TUI_IMAGE_MAX_COLS;
  kTuiImageMaxRows = CODE888_TUI_IMAGE_MAX_ROWS;

  { 刀 57：粘贴图片单文件字节上限（锚 grok placeholder 50-MB size cap） }
  kTuiImageMaxFileBytes = CODE888_TUI_IMAGE_MAX_FILE_BYTES;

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
  ARef 形如 `data:image/png;base64,<b64>`；五级门（对齐 TuiImageInspect，
  G13-2：deny-ext/empty/over-cap/bad-magic/mime-mismatch/broken-image）
  任一不过 → False。上限走 version 单源 50MB
 （kTuiImageMaxFileBytes；64MB 本地键已删，见附录草稿 G13-1）。
  ABytes 归调用方所有。生成网关 signature 不变。 }
function TuiImageFromDataUri(const ARef: string; out AMime: string;
  out ABytes: TBytes; out AMeta: TTuiImageMeta): Boolean;
{ G13 单源 guard 纯面（补刀 D1）：over-cap 比较唯一入口（默认 cap 传
  version 单源；小 cap 仅门测边界用）。64MB 键零消费由门测 +
  check-modules G13-SINGLE-SOURCE 双钉。 }
function TuiImageOverCap(ALen: Int64;
  ACap: Int64 = CODE888_TUI_IMAGE_MAX_FILE_BYTES): Boolean;

{ PNG 尺寸：IHDR 第 16/20 字节（大端）。非 PNG 签名或不足 24 字节 → False。
  渲染面只认 PNG（kitty f=100 直传）；其余格式降级文本。 }
function TuiPngSize(const ABytes: TBytes; out AW, AH: Integer): Boolean;

{ 像素 → cell 占位尺寸（锚 grok fit_image_to_cells：cell 宽高比 0.5——
  先按最大列适配，行超限再按最大行收窄；非法输入退化 1×1）。
  返回 False = 输入非法（宽/高 ≤ 0）。 }
function TuiFitImageToCells(AImgW, AImgH, AMaxCols, AMaxRows: Integer;
  out ACols, ARows: Integer): Boolean;

{ FNV-1a 64 指纹（委托 core checksum.fnv64 单源；空数据返回偏移值） }
function TuiImageHash64(const ABytes: TBytes): QWord;

{ 字节数 human 化（grok format_bytes：B / KB / MB，保留 1 位小数） }
function TuiFormatBytes(const AByteCount: Integer): string;

{ 降级/占位首行元数据文本（锚 grok metadata fallback 一行式：
  `🖼 PNG 640×480 (12.3 KB)`）。mime 显示去掉 image/ 前缀并大写。 }
function TuiImageMetaLine(const AMime: string; AWidth, AHeight,
  AByteLen: Integer): string;

type
  { 刀 55：半块像素 cell——一个字符格承载上下两像素
    （渲染面写 ▀ U+2580：fg=Top、bg=Bot；无真透明，alpha 已合黑） }
  TTuiHalfCell = packed record
    TopR, TopG, TopB: Byte;
    BotR, BotG, BotB: Byte;
  end;
  TTuiHalfCells = array of TTuiHalfCell;

{ PNG 字节 → 半块 cell 行序矩阵（刀 55，ipHalfBlock 协议降级渲染底座；
  tmux 内 kitty/sixel 不可达时的真彩像素路径）。
  管线：PngDecodeRgba（core 刀 54）→ TuiFitImageToCells 定 ACols×ARows
  → 最近邻缩放到 ACols × (ARows*2) 像素（alpha 预乘合黑）
  → 相邻两像素行打包成 cell 对。
  非 PNG / 解码失败 / 尺寸非法 → False（fail-closed 不抛）。 }
function TuiImageHalfBlockFromPng(const APng: TBytes;
  AMaxCols, AMaxRows: Integer; out ACols, ARows: Integer;
  out ACells: TTuiHalfCells): Boolean;

type
  { 刀 57：composer 粘贴图片占位符引用 }
  TTuiImageRef = record
    Placeholder: string;  { 完整 `[Image #N: path]` 串 }
    Path: string;         { 引用的本地路径 }
    Number: Integer;      { 占位序号 N }
  end;
  TTuiImageRefs = array of TTuiImageRef;

{ 刀 57：粘贴文本形状判定——trim 后单行且后缀 ∈ 图片白名单。
  只做形状（无 IO）：存在性/大小校验由调用方完成（锚 grok
  try_read_image_from_path：文件存在才算数）。APath 返回 trim 后路径。 }
function TuiLooksLikeImagePath(const APaste: string; out APath: string): Boolean;

{ 路径后缀 → mime（大小写不敏感）；白名单外 → ''。
  白名单与出站 SplitImageDataUri 一致：png/jpeg/gif/webp。 }
function TuiImageMimeOfPath(const APath: string): string;

{ 占位符文本 `[Image #N: path]`（grok 同款 wire 可读标记） }
function TuiImagePlaceholder(const APath: string; ANumber: Integer): string;

{ 从文本按出现序提取全部 `[Image #N: path]` 占位符 }
function TuiExtractImagePlaceholders(const AText: string): TTuiImageRefs;

{ 删除文本中所有 APlaceholder 出现（附件读取失败时剥离占位符，
  锚 grok orphan placeholder strip） }
function TuiStripPlaceholder(const AText, APlaceholder: string): string;

{ 字节魔数 → mime（png/jpeg/gif/webp）；未知/空 → ''。
  刀 58 剪贴板位图直粘的字节判定面（与路径后缀白名单同族）。 }
function TuiImageMimeOfBytes(const AData: TBytes): string;

{ T3 A6：占位符附件读取 → data URI（单个路径；失败 False，调用方剥占位符）。
  下沉自 runtimeport.RunTurnAsync 内嵌 LoadRef（桥只编排，IO 判据归 img 面；
  行为零变：后缀白名单 + 存在性 + 上限 + 空文件拒收 + 读异常吞 False）。
  P2-16 粘贴侧全门：读后经 `TuiImageInspect` 五级门（错后缀/坏魔数/坏头
  即拒，不等渲染才降级；上限/空文件沿旧判据，行为零变）。 }
function TuiLoadImageRefUri(const APath: string; out AUri: string): Boolean;

{ T6 F3：内存字节五级校验查询（纯函数，零 IO；fixture 用内存字节构造）。
  按序设门，任一拒收即 False + AReject 原因串：
  (1)后缀 allow-list（TuiImageMimeOfPath='' → 'deny-ext'）；
  (2)空字节（Length=0 → 'empty'）；
  (3)上限（Length>CODE888_TUI_IMAGE_MAX_FILE_BYTES → 'over-cap'，version 单源）；
  (4)魔数（TuiImageMimeOfBytes='' → 'bad-magic'，与后缀 mime 不一致 → 'mime-mismatch'）；
  (5)头探维度（core image.dispatch.ImageProbeInfo 只探头不全解码；
  失败 → 'broken-image'）。成功 True + AReject=''。 }
function TuiImageInspect(const AData: TBytes; const APath: string;
  out AMime: string; out AWidth, AHeight: Integer;
  out AReject: string): Boolean;

implementation

uses
  nextpas.core.encoding,
  nextpas.core.exception,
  nextpas.core.fs,
  nextpas.core.checksum.fnv64,
  nextpas.core.image.dispatch,
  nextpas.core.image.base,
  nextpas.core.image.png,
  nextpas.core.text.conv,
  nextpas.core.text.format,
  nextpas.core.text.utils;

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
var
  HashOf: function(const AData: TBytes): QWord;
begin
  { 内容指纹 = 通用 FNV-1a 64（core 反哺单源；空/nil → 偏移值语义同 core） }
  { 间接调用：core Fnv1a64OfBytes 为 inline，其内嵌 Fnv1a64Update 在直接展开点报 note }
  HashOf := @Fnv1a64OfBytes;
  Result := HashOf(ABytes);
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
  kPrefix = 'data:';
var
  LSemi, LComma: Integer;
  LHead, LEnc, LMime, LBytesMime: string;
  LBytes: TBytes;
  LW, LH: Integer;
  LInfo: TImageInfo;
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

  { G13 (1)deny-ext：头 mime 须进后缀白名单。data URI 无路径，后缀由头
    mime 派生 `x.<ext>` 经 TuiImageMimeOfPath 复判（白名单单源不分家；
    `image/svg+xml`/`image/bmp` 等旧 True+Valid=False，现 False）。 }
  LMime := LowerCase(LHead);
  if TuiImageMimeOfPath('x.' + System.Copy(LMime, 7,
    System.Length(LMime) - 6)) = '' then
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
  { G13 (2)empty }
  if System.Length(LBytes) = 0 then
    Exit;
  { G13 (3)over-cap：version 单源 50MB（G13-1；64MB 本地键已删） }
  if TuiImageOverCap(System.Length(LBytes)) then
    Exit;

  { G13 (4)bad-magic + mime-mismatch：魔数不明或与头 mime 不一致 → 拒
    （旧不验魔数，非图/错配字节曾 True+Valid=False，现 False）。 }
  LBytesMime := TuiImageMimeOfBytes(LBytes);
  if LBytesMime = '' then
    Exit;
  if LBytesMime <> LMime then
    Exit;
  { G13 (5)broken-image：头探维度先行（core image.dispatch.ImageProbeInfo
    只探头不全解码，永不抛；全解码仅按需在 G11 LRU）。截断等魔数过但
    维度过不去的字节旧 True+Valid=False，现 False。 }
  if not ImageProbeInfo(LBytes, LInfo) then
    Exit;

  AMime := LMime;
  AMeta.Mime := AMime;
  AMeta.ByteLen := System.Length(LBytes);
  AMeta.Hash := TuiImageHash64(LBytes);
  { 只有 PNG 能 kitty f=100 直传（core P5 前占位，见附录草稿 G13-4）；
    其余格式 → 元数据降级（Valid=False 时 Width/Height 保持 0，零可见变化；
    inspect 侧维度照常返回，两门分工不变，见 G13-2）。统一在此解析。 }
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

{ UI 线程炸弹封口（外来字节限维：主解码成功分支本地验维拒收，失败分支
  走 core 限参解码；三仓一致：codex 2048/6000 边、grok 2000 边 + 2.4M
  像素区）：边 ≤ 4096（4K 截图可用）且面积 ≤ 16M 像素。
  策略值由本单元定，限参执行由 core PngDecodeRgbaWithLimits 单源承接。 }
const
  kTuiPngMaxSide = 4096;
  kTuiPngMaxPixels: Int64 = 16777216;

function TuiImageHalfBlockFromPng(const APng: TBytes;
  AMaxCols, AMaxRows: Integer; out ACols, ARows: Integer;
  out ACells: TTuiHalfCells): Boolean;
var
  LRgba: TBytes;
  LW, LH: Integer;
  PW, PH: Integer;
  X, Y: Integer;
  SX, SY: Integer;
  SI, CI: Integer;
  LA: Byte;
  LInfo: TImageInfo;
begin
  ACols := 0;
  ARows := 0;
  ACells := nil;
  Result := False;
  { core 解码器 fail-closed 抛错（签名/结构/参数）→ 边界层转 False：
    外来 data URI 可能损坏，渲染面只降级不炸 }
  try
    LRgba := ImageDecode(APng, LInfo);
    LW := LInfo.Width;
    LH := LInfo.Height;
    { 炸弹封口（主解码成功分支亦执行：core 默认帽 16384 宽于策略 4096，
      不检即放行 4097..16383，“边 ≤ 4096 可用”落空；面积同检。
      拒绝面：ACols/ARows 已清零，Result 仍 False，直接退出）。 }
    if (LW > kTuiPngMaxSide) or (LH > kTuiPngMaxSide) or
      (Int64(LW) * Int64(LH) > kTuiPngMaxPixels) then
      Exit;
  except
    { 第二实现已删除：同函数 core 限参形态承接炸弹封口（与旧兜底同帽）；
      抛错（含 CRC 不容忍——旧兜底曾放行坏 CRC，现 fail-closed 收紧）→
      降级 False，不炸 }
    try
      LRgba := PngDecodeRgbaWithLimits(APng, LW, LH,
        kTuiPngMaxSide, kTuiPngMaxPixels);
    except
      Exit;
    end;
    if System.Length(LRgba) = 0 then Exit;
  end;
  if not TuiFitImageToCells(LW, LH, AMaxCols, AMaxRows, ACols, ARows) then
    Exit;
  { 目标像素网格：每 cell 宽 1 像素、高 2 像素（▀ 上 fg 下 bg） }
  PW := ACols;
  PH := ARows * 2;
  SetLength(ACells, ACols * ARows);
  for Y := 0 to PH - 1 do
    for X := 0 to PW - 1 do
    begin
      SX := (X * LW) div PW;
      SY := (Y * LH) div PH;
      SI := (SY * LW + SX) * 4;
      { alpha 合黑：c*a div 255 —— 半块字符无透明通道，暗底预乘 }
      LA := LRgba[SI + 3];
      CI := (Y shr 1) * ACols + X;
      if Odd(Y) then
      begin
        ACells[CI].BotR := (LRgba[SI] * LA) div 255;
        ACells[CI].BotG := (LRgba[SI + 1] * LA) div 255;
        ACells[CI].BotB := (LRgba[SI + 2] * LA) div 255;
      end
      else
      begin
        ACells[CI].TopR := (LRgba[SI] * LA) div 255;
        ACells[CI].TopG := (LRgba[SI + 1] * LA) div 255;
        ACells[CI].TopB := (LRgba[SI + 2] * LA) div 255;
      end;
    end;
  Result := True;
end;

function TuiLooksLikeImagePath(const APaste: string; out APath: string): Boolean;
var
  LT: string;
begin
  APath := '';
  Result := False;
  LT := Trim(APaste);
  if LT = '' then
    Exit;
  { 单行判定：含换行 = 多行粘贴，不是单一路径 }
  if (System.Pos(#10, LT) > 0) or (System.Pos(#13, LT) > 0) then
    Exit;
  if TuiImageMimeOfPath(LT) = '' then
    Exit;
  APath := LT;
  Result := True;
end;

function TuiImageMimeOfPath(const APath: string): string;
var
  I, LDot: Integer;
  LExt: string;
begin
  Result := '';
  LDot := 0;
  for I := System.Length(APath) downto 1 do
    if APath[I] = '.' then
    begin
      LDot := I;
      Break;
    end;
  if LDot = 0 then
    Exit;
  LExt := LowerCase(System.Copy(APath, LDot + 1,
    System.Length(APath) - LDot));
  if LExt = 'png' then
    Result := 'image/png'
  else if (LExt = 'jpg') or (LExt = 'jpeg') then
    Result := 'image/jpeg'
  else if LExt = 'gif' then
    Result := 'image/gif'
  else if LExt = 'webp' then
    Result := 'image/webp';
end;

function TuiImagePlaceholder(const APath: string; ANumber: Integer): string;
begin
  Result := '[Image #' + IntToStr(ANumber) + ': ' + APath + ']';
end;

function TuiExtractImagePlaceholders(const AText: string): TTuiImageRefs;
const
  kHead = '[Image #';
var
  I, J, K, LClose, LNum: Integer;
  LNumStr, LPath: string;
begin
  Result := nil;
  I := 1;
  while I <= System.Length(AText) - System.Length(kHead) + 1 do
  begin
    if System.Copy(AText, I, System.Length(kHead)) = kHead then
    begin
      { 占位序号数字段 }
      J := I + System.Length(kHead);
      K := J;
      while (K <= System.Length(AText)) and (AText[K] >= '0') and
            (AText[K] <= '9') do
        Inc(K);
      LNumStr := System.Copy(AText, J, K - J);
      if (LNumStr <> '') and (K <= System.Length(AText)) and (AText[K] = ':') then
      begin
        { 找收尾 ']' }
        LClose := 0;
        for J := K + 1 to System.Length(AText) do
          if AText[J] = ']' then
          begin
            LClose := J;
            Break;
          end;
        if LClose > 0 then
        begin
          LPath := Trim(System.Copy(AText, K + 1, LClose - K - 1));
          if LPath <> '' then
          begin
            LNum := 0;
            for J := 1 to System.Length(LNumStr) do
              LNum := LNum * 10 + (Ord(LNumStr[J]) - Ord('0'));
            SetLength(Result, System.Length(Result) + 1);
            Result[High(Result)].Placeholder :=
              System.Copy(AText, I, LClose - I + 1);
            Result[High(Result)].Path := LPath;
            Result[High(Result)].Number := LNum;
            I := LClose;   { 循环末 Inc 越过整个占位符 }
          end;
        end;
      end;
    end;
    Inc(I);
  end;
end;

function TuiStripPlaceholder(const AText, APlaceholder: string): string;
var
  I: Integer;
begin
  Result := AText;
  if APlaceholder = '' then
    Exit;
  repeat
    I := System.Pos(APlaceholder, Result);
    if I = 0 then
      Break;
    System.Delete(Result, I, System.Length(APlaceholder));
  until False;
end;

function TuiImageMimeOfBytes(const AData: TBytes): string;
begin
  Result := '';
  if System.Length(AData) < 4 then
    Exit;
  { PNG：89 50 4E 47 }
  if (AData[0] = $89) and (AData[1] = $50) and (AData[2] = $4E) and
     (AData[3] = $47) then
    Exit('image/png');
  { JPEG：FF D8 FF }
  if (AData[0] = $FF) and (AData[1] = $D8) and (AData[2] = $FF) then
    Exit('image/jpeg');
  { GIF：'GIF8' }
  if (AData[0] = Ord('G')) and (AData[1] = Ord('I')) and
     (AData[2] = Ord('F')) and (AData[3] = Ord('8')) then
    Exit('image/gif');
  { WebP：'RIFF'....'WEBP' }
  if (System.Length(AData) >= 12) and
     (AData[0] = Ord('R')) and (AData[1] = Ord('I')) and
     (AData[2] = Ord('F')) and (AData[3] = Ord('F')) and
     (AData[8] = Ord('W')) and (AData[9] = Ord('E')) and
     (AData[10] = Ord('B')) and (AData[11] = Ord('P')) then
    Exit('image/webp');
end;

function TuiLoadImageRefUri(const APath: string; out AUri: string): Boolean;
var
  LMime: string;
  LB: TBytes;
  LDummyW, LDummyH: Integer;
  LReject: string;
begin
  Result := False;
  AUri := '';
  LMime := TuiImageMimeOfPath(APath);
  if (LMime = '') or (not FileExists(APath))
     or TuiImageOverCap(FileSize(APath)) then
    Exit;
  try
    LB := ReadFile(APath);
  except
    on E: EIOError do Exit;
    on E: EArgumentError do Exit;
  end;
  if System.Length(LB) = 0 then
    Exit;
  { P2-16 粘贴侧全门（G13-7 分布表首项兑现）：读后经 `TuiImageInspect`
    五级门（错后缀/坏魔数/坏头即拒，不等渲染网关才降级；上限/空文件
    沿旧判据先行，行为零变——旧拒项仍拒，旧放行项中坏图转拒）。 }
  if not TuiImageInspect(LB, APath, LMime, LDummyW, LDummyH, LReject) then
    Exit;
  AUri := 'data:' + LMime + ';base64,' + Base64Encode(LB);
  Result := True;
end;

function TuiImageInspect(const AData: TBytes; const APath: string;
  out AMime: string; out AWidth, AHeight: Integer;
  out AReject: string): Boolean;
var
  LPathMime, LBytesMime: string;
  LInfo: TImageInfo;
begin
  AMime := '';
  AWidth := 0;
  AHeight := 0;
  AReject := '';
  Result := False;
  { (1)后缀 allow-list }
  LPathMime := TuiImageMimeOfPath(APath);
  if LPathMime = '' then
  begin
    AReject := 'deny-ext';
    Exit;
  end;
  { (2)空字节 }
  if System.Length(AData) = 0 then
  begin
    AReject := 'empty';
    Exit;
  end;
  { (3)上限（version 单源，防超大字节内存风暴） }
  if TuiImageOverCap(System.Length(AData)) then
  begin
    AReject := 'over-cap';
    Exit;
  end;
  { (4)魔数 + 后缀一致性 }
  LBytesMime := TuiImageMimeOfBytes(AData);
  if LBytesMime = '' then
  begin
    AReject := 'bad-magic';
    Exit;
  end;
  if LBytesMime <> LPathMime then
  begin
    AReject := 'mime-mismatch';
    Exit;
  end;
  { (5)头探维度：core image.dispatch.ImageProbeInfo 只探头不全解码
    （core WI-11 头快道：六格式经后端 *ProbeDims 单源，零全解码回退，永不抛） }
  if not ImageProbeInfo(AData, LInfo) then
  begin
    AReject := 'broken-image';
    Exit;
  end;
  AMime := LPathMime;
  AWidth := LInfo.Width;
  AHeight := LInfo.Height;
  Result := True;
end;

{ G13 单源 guard 纯面（补刀 D1）：over-cap 比较唯一入口。 }
function TuiImageOverCap(ALen: Int64;
  ACap: Int64 = CODE888_TUI_IMAGE_MAX_FILE_BYTES): Boolean;
begin
  Result := ALen > ACap;
end;

end.