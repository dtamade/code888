unit code888.tools.media;

{**
 * tools/media — 多媒体生成网关最小面（K6.9，tools 单模块；语音管道后继）。
 *
 * 现状诚实面：显示侧已有（tui.img kitty/sixel 占位渲染），生成侧无模型——
 * 本工具为 `image_generate` 注册面 + 输入校验（prompt 非空 + size 枚举 +
 * 数量帽）+ fail-closed（无图像提供方配置即具名拒绝，不伪造字节）。
 * 经 Tool + permission 裁决（pcNet），不自建模型；语音管道明确后继。
 *
 * K13 校验链五级门（对照 grok-build xai-grok-image 四级门 + 解码炸弹上限）：
 * 嗅探（magic）→ allow-list（PNG/JPEG/GIF/WebP/BMP，TIFF 不在 core 面内故拒）→
 * 结构完整性（头尺寸可探）→ 全解码上限（头探先行，超 16MP 即拒，不解码）→
 * 转码（PNG→PNG 直通校验；其余格式头探通过即收，不自研转码器）。
 * 全部经 core image.dispatch 单源（ImageProbeInfo 头探 + DetectImageFormat
 * 嗅探），本单元只做门面裁决 + 具名理由，不碰像素。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.image.base,
  nextpas.core.image.dispatch,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

const
  TOOL_IMAGE_GENERATE = 'image_generate';
  kImageMaxCount = 4;         { 单次数量帽（防提示词淹没计费） }
  kImageMaxPromptChars = 2000;{ prompt 字符帽 }
  { K13 阈值单源别名：16MP 炸弹上限 = core GRAPHICS_MAX_PIXELS，经 image.base 透传；
    本别名仅 CONTRACT/门测可读，执行仍以 IMAGE_MAX_PIXELS 为准，不自立第二阈值。 }
  kImageMaxPixels = IMAGE_MAX_PIXELS;
  { allow-list 文面（执行以集合为准，见 ImageAllowListed 单源）。 }
  kImageAllowListText = 'png,jpeg,gif,webp,bmp';

{ 网关调用（未配置提供方即 fail-closed False + 具名 Error；
  语音 kind 即拒绝并指后继，不抛） }
function ToolImageGenerate(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;

{ K13 校验链五级门（纯门面裁决 + 具名理由；像素零触碰）：
  输入为 PNG/JPEG/GIF/WebP/BMP 文件字节 → 按级返回校验结论；
  任一级红即 False + 具名 Error。 voice kind 不走本入口（网关侧已拒）。 }
type
  TImageInspectVerdict = (iivOk, iivSniffFail, iivFormatDenied, iivTruncated,
    iivTooLarge);
function ImageInspectBytes(const AData: TBytes; out AVerdict: TImageInspectVerdict;
  out ADetail: string): Boolean;

{ K13 L2 单源：allow-list 判定（PNG/JPEG/GIF/WebP/BMP；QOI/TIFF 等拒）。 }
function ImageAllowListed(AFormat: TImageFormat): Boolean;
{ K13 L4 纯谓词：像素超 16MP 即 True（含非法维数 True，fail-closed）。
  头探已在 core 侧同阈值先拦，本谓词为纵深（探针放宽/无帽格式仍拒）。 }
function ImagePixelsExceedsCap(AWidth, AHeight: Integer): Boolean;
{ K13 阈值文面单源（CONTRACT/门测可读；执行仍以各门代码为准）。 }
function ImageGateThresholdsText: string;

implementation

uses
  nextpas.core.text.conv,
  code888.shared.jsonscalar,
  code888.tools.errors;

function ToolImageGenerate(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;
var
  NV: TJsonValue;
  LPrompt, LSize, LKind: string;
  LCount: Integer;
begin
  AResult := Default(TToolResult);
  if not AInput.IsObject then
  begin
    AResult := MakeErrResultCtx(TOOL_IMAGE_GENERATE, ACtx.LogicalRoot,
      AInput, ToolInputMustBeObjectText);
    Exit(False);
  end;
  LKind := JsonScalarStr(AInput, 'kind', 'image');
  if LowerCase(Trim(LKind)) <> 'image' then
  begin
    AResult := MakeErrResultCtx(TOOL_IMAGE_GENERATE, ACtx.LogicalRoot,
      AInput, 'voice pipeline is a successor, not implemented');
    Exit(False);
  end;
  NV := AInput.ObjectGet('prompt');
  if (not NV.IsValid) or (NV.Kind <> jnkString) or
    (Trim(NV.AsStr.ToString) = '') then
  begin
    AResult := MakeErrResultCtx(TOOL_IMAGE_GENERATE, ACtx.LogicalRoot,
      AInput, 'missing required field: prompt');
    Exit(False);
  end;
  LPrompt := NV.AsStr.ToString;
  if Length(LPrompt) > kImageMaxPromptChars then
  begin
    AResult := MakeErrResultCtx(TOOL_IMAGE_GENERATE, ACtx.LogicalRoot,
      AInput, 'prompt exceeds 2000 chars');
    Exit(False);
  end;
  LSize := JsonScalarStr(AInput, 'size', '1024x1024');
  if (LSize <> '1024x1024') and (LSize <> '1024x1792') and
    (LSize <> '1792x1024') then
  begin
    AResult := MakeErrResultCtx(TOOL_IMAGE_GENERATE, ACtx.LogicalRoot,
      AInput, 'size must be 1024x1024/1024x1792/1792x1024');
    Exit(False);
  end;
  LCount := Integer(JsonScalarInt(AInput, 'count', 1));
  if (LCount < 1) or (LCount > kImageMaxCount) then
  begin
    AResult := MakeErrResultCtx(TOOL_IMAGE_GENERATE, ACtx.LogicalRoot,
      AInput, 'count must be 1..4');
    Exit(False);
  end;
  { 无图像提供方配置：fail-closed（具名，不伪造字节；携带已校验参数回显） }
  AResult := MakeErrResultCtx(TOOL_IMAGE_GENERATE, ACtx.LogicalRoot, AInput,
    'image provider not configured (prompt ' +
    IntToStr(Length(LPrompt)) + ' chars, size ' + LSize + ')');
  Result := False;
end;

function ImageFormatName(AFormat: TImageFormat): string;
begin
  case AFormat of
    ifPng: Result := 'png';
    ifJpeg: Result := 'jpeg';
    ifWebP: Result := 'webp';
    ifBmp: Result := 'bmp';
    ifGif: Result := 'gif';
    ifQoi: Result := 'qoi';
  else
    Result := 'unknown';
  end;
end;

function ImageAllowListed(AFormat: TImageFormat): Boolean;
begin
  Result := AFormat in [ifPng, ifJpeg, ifGif, ifWebP, ifBmp];
end;

function ImagePixelsExceedsCap(AWidth, AHeight: Integer): Boolean;
begin
  if (AWidth <= 0) or (AHeight <= 0) then
    Exit(True);
  Result := Int64(AWidth) * Int64(AHeight) > kImageMaxPixels;
end;

function ImageGateThresholdsText: string;
begin
  Result := 'L1 sniff magic; L2 allow-list=' + kImageAllowListText +
    '; L3 header probe; L4 max_pixels=' + IntToStr(kImageMaxPixels) +
    '; L5 transcode passthrough; prompt_chars=' + IntToStr(kImageMaxPromptChars) +
    '; count=1..' + IntToStr(kImageMaxCount);
end;

function ImageInspectBytes(const AData: TBytes; out AVerdict: TImageInspectVerdict;
  out ADetail: string): Boolean;
var
  Fmt: TImageFormat;
  Info: TImageInfo;
begin
  AVerdict := iivSniffFail;
  ADetail := '';
  { L1 嗅探：magic 不识别即拒 }
  Fmt := DetectImageFormat(AData);
  if Fmt = ifUnknown then
  begin
    ADetail := 'unrecognized image magic';
    Exit(False);
  end;
  { L2 allow-list：PNG/JPEG/GIF/WebP/BMP（QOI/TIFF 不在收敛面内，单源见 ImageAllowListed） }
  if not ImageAllowListed(Fmt) then
  begin
    AVerdict := iivFormatDenied;
    ADetail := 'format not in allow-list: ' + ImageFormatName(Fmt);
    Exit(False);
  end;
  { L3 结构完整性：头尺寸可探（未知/截断即拒） }
  FillChar(Info, SizeOf(Info), 0);
  if not ImageProbeInfo(AData, Info) then
  begin
    AVerdict := iivTruncated;
    ADetail := 'header probe failed (truncated or corrupt): ' + ImageFormatName(Fmt);
    Exit(False);
  end;
  { L4 全解码上限：头探先行，超 16MP 即拒，不解码（解码炸弹上限；
    单源 kImageMaxPixels（= core IMAGE_MAX_PIXELS）；非法维数同样拒。
    core 头探同阈值先拦，本门为纵深，见 ImagePixelsExceedsCap）。 }
  if ImagePixelsExceedsCap(Info.Width, Info.Height) then
  begin
    if (Info.Width <= 0) or (Info.Height <= 0) then
    begin
      AVerdict := iivTruncated;
      ADetail := 'invalid dimensions';
    end
    else
    begin
      AVerdict := iivTooLarge;
      ADetail := 'dimensions exceed 16MP bomb limit';
    end;
    Exit(False);
  end;
  { L5 转码：头探通过即收（PNG→PNG 直通校验；其余格式不自研转码器，
    转码执行面为后继，本门只验可解码性） }
  AVerdict := iivOk;
  ADetail := ImageFormatName(Fmt);
  Result := True;
end;

end.
