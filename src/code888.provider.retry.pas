{ code888.provider.retry — 重试提示钳帽叶子（LR-54 SCC 拆分）

  provider 与 provider.sampling 都需要 Retry-After 钳帽；把纯函数下沉到
  叶子单元，避免 sampling 反向 uses provider。单一实现：provider 的公开
  LLMClampRetryHintMs 转调本单元。
}
unit code888.provider.retry;

{$I nextpas.core.settings.inc}

interface

{ 负哨兵透传；>0 钳到 CODE888_LLM_RETRY_CAP_MS（与流路径同帽）。 }
function LLMClampRetryHintMs(ARetryAfterMs: Int64): Int64;

implementation

uses
  nextpas.core.base,
  nextpas.core.agent.resilience,
  code888.version;

function LLMClampRetryHintMs(ARetryAfterMs: Int64): Int64;
begin
  Result := ClampHintMs(ARetryAfterMs, CODE888_LLM_RETRY_CAP_MS);
end;

end.
