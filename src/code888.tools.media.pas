unit code888.tools.media;

{**
 * tools/media — 多媒体生成网关最小面（K6.9，tools 单模块；语音管道后继）。
 *
 * 现状诚实面：显示侧已有（tui.img kitty/sixel 占位渲染），生成侧无模型——
 * 本工具为 `image_generate` 注册面 + 输入校验（prompt 非空 + size 枚举 +
 * 数量帽）+ fail-closed（无图像提供方配置即具名拒绝，不伪造字节）。
 * 经 Tool + permission 裁决（pcNet），不自建模型；语音管道明确后继。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.protocol,
  code888.tools.base;

const
  TOOL_IMAGE_GENERATE = 'image_generate';
  kImageMaxCount = 4;         { 单次数量帽（防提示词淹没计费） }
  kImageMaxPromptChars = 2000;{ prompt 字符帽 }

{ 网关调用（未配置提供方即 fail-closed False + 具名 Error；
  语音 kind 即拒绝并指后继，不抛） }
function ToolImageGenerate(const ACtx: TToolContext; const AInput: TJsonValue;
  out AResult: TToolResult): Boolean;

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
      AInput, 'input must be an object');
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

end.
