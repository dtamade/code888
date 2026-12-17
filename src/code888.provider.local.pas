unit code888.provider.local;

{**
 * R76 — 本地模型自动发现。
 *
 * 为什么：四家里只有 opencode 在零配置下真能出结果——它内置免费档。
 * 那个模式要有人付费，本仓不做。但「零配置就能看到真结果」还有一条不需要
 * 花钱的路：**用户本机可能已经在跑模型**（Ollama / llama.cpp / LM Studio 等
 * 都提供 OpenAI 兼容端点）。此前这些服务对 code888 完全不可见，用户拿到
 * fake-reply 时并不知道本机就有能用的模型。
 *
 * 本单元只做两件事：探测候选端点是否在跑，以及**说出它是什么**。
 *
 * 契约：
 *  · 探测严格限本机回环（127.0.0.1），绝不扫局域网——那不是「本地模型」。
 *  · 超时短（默认 300ms），零配置路径不能被网络探测拖慢。
 *  · 探测失败 = 不存在，不报错、不重试、不影响原有 fake/凭据路径。
 *  · 只在**没有任何凭据**时参与决策（凭据优先，见 cli.analyze）。
 *  · 每个候选都返回可展示的名字与 base URL，供提示用户"正在用本机模型"。
 *
 * 借鉴：Ollama 的 /api/tags 与 OpenAI 兼容 /v1/models 是事实标准形状；
 * 这里只探端口与路径可达性，不解析模型清单（模型名交给 provider 层与
 * CODE888_OPENAI_MODEL 缺省，避免在本单元引入第二个模型目录）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

type
  { 一个被识别为「本机模型服务」的候选。Found 为 False 时其余字段无意义。 }
  TLocalModelEndpoint = record
    Found: Boolean;
    { 展示名（给用户看："Ollama"、"llama.cpp"…） }
    Name: string;
    { OpenAI 兼容 base URL，可直接喂给 openai_compat（形如
      http://127.0.0.1:11434/v1） }
    BaseURL: string;
    { 探测命中的端口 }
    Port: UInt16;
  end;

const
  { 探测超时：零配置路径上的额外延迟上限。300ms 足够连本机回环，
    又不足以让用户在交互里察觉到。 }
  kLocalProbeTimeoutMs = 300;

{ 依次探测已知本地服务，返回第一个可用的。
  AExcludePort：跳过某端口（用于负向控制与自我排除），0 = 不排除。
  返回 Found=False 表示本机没有可用的本地模型服务——调用方应继续原有
  fake/凭据决策，而不是把它当错误。 }
function DetectLocalModel(out AEndpoint: TLocalModelEndpoint): Boolean;
function DetectLocalModelExcluding(APort: UInt16;
  out AEndpoint: TLocalModelEndpoint): Boolean;

{ 把探测结果格式化为一行用户提示（stderr 用）：
  `note: using local model server "Ollama" at http://127.0.0.1:11434/v1` }
function LocalModelNotice(const AEndpoint: TLocalModelEndpoint): string;

implementation

uses
  nextpas.core.net;

const
  { 候选表：端口 → 展示名。只放回环地址，绝不扫别的机器。
    Ollama 默认 11434；llama.cpp server 默认 8080；LM Studio 默认 1234。
    vLLM / text-generation-inference 常见 8000。 }
  kCandidates: array[0..3] of record
    Port: UInt16;
    Name: string;
  end = (
    (Port: 11434; Name: 'Ollama'),
    (Port: 8080; Name: 'llama.cpp'),
    (Port: 1234; Name: 'LM Studio'),
    (Port: 8000; Name: 'vLLM')
  );

function PortOpen(const APort: UInt16): Boolean;
var
  LConn: ITcpStream;
begin
  try
    LConn := TcpConnect('127.0.0.1', APort, kLocalProbeTimeoutMs);
    Result := LConn <> nil;
  except
    { 探测绝不向上抛：本机没有服务是正常状态，不是错误。 }
    Result := False;
  end;
end;

function DetectLocalModelExcluding(APort: UInt16;
  out AEndpoint: TLocalModelEndpoint): Boolean;
var
  I: Integer;
begin
  AEndpoint := Default(TLocalModelEndpoint);
  for I := 0 to High(kCandidates) do
  begin
    if (APort <> 0) and (kCandidates[I].Port = APort) then
      Continue;
    if not PortOpen(kCandidates[I].Port) then
      Continue;
    AEndpoint.Found := True;
    AEndpoint.Name := kCandidates[I].Name;
    AEndpoint.Port := kCandidates[I].Port;
    AEndpoint.BaseURL := 'http://127.0.0.1:' +
      IntToStr(kCandidates[I].Port) + '/v1';
    Exit(True);
  end;
  Result := False;
end;

function DetectLocalModel(out AEndpoint: TLocalModelEndpoint): Boolean;
begin
  Result := DetectLocalModelExcluding(0, AEndpoint);
end;

function LocalModelNotice(const AEndpoint: TLocalModelEndpoint): string;
begin
  if not AEndpoint.Found then
    Exit('');
  Result := 'note: using local model server "' + AEndpoint.Name + '" at ' +
    AEndpoint.BaseURL + ' (no API key needed; nothing leaves this machine)';
end;

end.
