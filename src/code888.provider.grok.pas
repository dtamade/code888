unit code888.provider.grok;
{**
 * grok 具名适配器（P6 T-P2）：xAI Grok 薄继承。
 *
 * wire 零复制：继承 TOpenAICompatProvider（chat 线形），出站经 core
 * openai 编码器（reasoning_effort 键上送规则沿 openai.encode；
 * T-P3 选项原串未落地前透传即继承链保持），入站 thinking 经
 * reasoning_content/reasoning 别名解码（沿 openai.decode + 继承的
 * stream mapper，非流经 CoreDecodeOpenAINonStream）。
 * citations/cost 无域载体，T-P9 未落地先舍去（不断流；见 T-P9 注记）。
 * 默认 BaseURL https://api.x.ai/v1（沿 core CGROK_DEFAULT_BASE_URL，经
 * AgentJoinWireUrl 得 https://api.x.ai/v1/chat/completions）。
 * 能力沿 core GROK_CAPS（文本/工具/流式）。
 * 注册名 grok；别名 xai 经 CanonicalProviderName 折叠（此处只注册 grok，
 * 不双注册，防注册表双真相）。
 * 禁止 uses FPC RTL；只 nextpas.core.* facade + code888.*。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.provider,
  code888.provider.openai;

type
  { Grok 薄继承：仅默认址 + 注册名 + 展示名差异；采样 extras/泵/刷新/
    重试沿 TOpenAICompatProvider + TCompatAdapterBase 单源。 }
  TGrokProvider = class(TOpenAICompatProvider)
  public
    constructor Create(const AModel: string = 'grok-beta');
    function GetModels: specialize TArray<TLLMModel>; override;
  end;

procedure EnsureGrokRegistered(const AModel: string = 'grok-beta');

const
  { Grok 默认基址单源（沿 core CGROK_DEFAULT_BASE_URL；尾段 /v1 由
    JoinProviderBaseURL + '/chat/completions' 拼出完整线址）。 }
  CODE888_GROK_DEFAULT_BASE_URL = 'https://api.x.ai/v1';

implementation

constructor TGrokProvider.Create(const AModel: string);
begin
  inherited Create(AModel);
  { 父构造落 openai 默认址；此处覆为 Grok 默认（FBaseURL 为基座
    protected，直接赋值零 wire 复制；空串回落父缺省为已知边缘，
    装配层永不传空串，见 TryAssembleGrok）。 }
  FBaseURL := CODE888_GROK_DEFAULT_BASE_URL;
end;

function TGrokProvider.GetModels: specialize TArray<TLLMModel>;
begin
  Result := nil;
  SetLength(Result, 1);
  Result[0].Id := FModel;
  Result[0].DisplayName := 'Grok: ' + FModel;
end;

procedure EnsureGrokRegistered(const AModel: string);
var
  P: TLLMProvider;
begin
  if ProviderRegistered('grok') then
    Exit;
  P := TGrokProvider.Create(AModel);
  RegisterProvider('grok', P);
end;

end.
