unit code888.provider.assemble;

{**
 * S25 — provider 装配点：环境变量驱动解析默认 provider。
 *
 * 优先级：
 *   1. ANTHROPIC_API_KEY        → anthropic（模型 ANTHROPIC_MODEL，缺省 claude-sonnet-4）
 *   2. OPENAI_API_KEY           → openai_compat（模型 OPENAI_MODEL 缺省 gpt-4o-mini；
 *                                  base URL OPENAI_BASE_URL 可覆写）
 *   3. 两者皆无                  → fake（零网络默认，TUI 首跑可直接演示）
 *
 * 与 cli/server 的 fake-兜底语义一致；TUI 与后续 CLI 真跑共用此装配点。
 * 禁止 uses FPC SysUtils。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.provider;

function ResolveConfiguredProvider: TLLMProvider;

implementation

uses
  nextpas.core.os.env,
  code888.provider.fake,
  code888.provider.anthropic,
  code888.provider.openai;

function ResolveConfiguredProvider: TLLMProvider;
var
  Key, Model, Base: string;
begin
  Key := GetEnv('ANTHROPIC_API_KEY');
  if Key <> '' then
  begin
    Model := GetEnv('ANTHROPIC_MODEL');
    if Model = '' then
      Model := 'claude-sonnet-4-20250514';
    EnsureAnthropicMessagesRegistered(Model);
    Result := ResolveProvider('anthropic');
    Result.SetAPIKey(Key);
    Exit;
  end;
  Key := GetEnv('OPENAI_API_KEY');
  if Key <> '' then
  begin
    Model := GetEnv('OPENAI_MODEL');
    if Model = '' then
      Model := 'gpt-4o-mini';
    EnsureOpenAICompatRegistered(Model);
    Result := ResolveProvider('openai_compat');
    Result.SetAPIKey(Key);
    Base := GetEnv('OPENAI_BASE_URL');
    if Base <> '' then
      Result.SetBaseURL(Base);
    Exit;
  end;
  if ProviderRegistered('fake') then
    Exit(ResolveProvider('fake'));
  EnsureFakeRegistered;
  Result := ResolveProvider('fake');
end;

end.