unit code888.provider.assemble;

{**
 * S25 — provider 装配点：环境变量驱动解析默认 provider。
 *
 * 前缀契约（env-secrets-draft.md §1）：供应商 env 统一 `CODE888_<VENDOR>_`。
 * 优先级：
 *   1. CODE888_CLAUDE_API_KEY      → anthropic（模型 CODE888_CLAUDE_MODEL，缺省 claude-sonnet-4）
 *   2. CODE888_OPENAI_API_KEY      → openai_compat（模型 CODE888_OPENAI_MODEL 缺省 gpt-4o-mini；
 *                                    base URL CODE888_OPENAI_BASE_URL 可覆写）
 *   3. 两者皆无                    → fake（零网络默认，TUI 首跑可直接演示）
 *
 * 与 cli/server 的 fake-兜底语义一致；TUI 与后续 CLI 真跑共用此装配点。
 * 禁止 uses FPC SysUtils。
 * 漂移修复 2026-08-16：原读裸 ANTHROPIC_*/OPENAI_*，与 doctor 的 CODE888_* 检查不一致。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.provider;

function ResolveConfiguredProvider: TLLMProvider;

implementation

uses
  nextpas.core.os.env,
  nextpas.core.http.base,
  { client 单元直连（仅 io/net/tls/http 基础接口）；聚合单元 impl.h1
    会拉 server conn 链 → math.scalar（main 在途改动暂不可编译，绕开） }
  nextpas.core.http.impl.h1.client,
  code888.provider.transport,
  code888.provider.fake,
  code888.provider.http,
  code888.provider.anthropic,
  code888.provider.openai;

{ 刀 56：env 装配的真 provider 注入生产 H1 transport——修复既有缺口
  （此前 env 配 KEY 后 provider 无 transport 必失败，真 HTTP 出站不可达；
  门测走 scripted/canned 不经此）。默认选项 + 30s 超时/10s 连接超时 }
function DefaultLLMTransport: ILLMTransport;
var
  Opts: TH1ClientTransportOptions;
begin
  Opts := Default(TH1ClientTransportOptions);
  Opts.Timeout := 30000;
  Opts.ConnectTimeout := 10000;
  Result := THttpLLMTransport.Create(NewH1ClientTransport(Opts));
end;

function ResolveConfiguredProvider: TLLMProvider;
var
  Key, Model, Base: string;
begin
  Key := GetEnv('CODE888_CLAUDE_API_KEY');
  if Key <> '' then
  begin
    Model := GetEnv('CODE888_CLAUDE_MODEL');
    if Model = '' then
      Model := 'claude-sonnet-4-20250514';
    EnsureAnthropicMessagesRegistered(Model);
    Result := ResolveProvider('anthropic');
    Result.SetAPIKey(Key);
    { transport 注入点在具体类（基类只管 key/baseurl）；装配层类型受控 }
    (Result as TAnthropicMessagesProvider).SetTransport(DefaultLLMTransport);
    Base := GetEnv('CODE888_CLAUDE_BASE_URL');
    if Base <> '' then
      Result.SetBaseURL(Base);
    { K64 真流式开关：CODE888_CLAUDE_STREAM=1 → SSE 活流出站（边读边解） }
    if GetEnv('CODE888_CLAUDE_STREAM') = '1' then
      (Result as TAnthropicMessagesProvider).SetStream(True);
    Exit;
  end;
  Key := GetEnv('CODE888_OPENAI_API_KEY');
  if Key <> '' then
  begin
    Model := GetEnv('CODE888_OPENAI_MODEL');
    if Model = '' then
      Model := 'gpt-4o-mini';
    EnsureOpenAICompatRegistered(Model);
    Result := ResolveProvider('openai_compat');
    Result.SetAPIKey(Key);
    (Result as TOpenAICompatProvider).SetTransport(DefaultLLMTransport);
    Base := GetEnv('CODE888_OPENAI_BASE_URL');
    if Base <> '' then
      Result.SetBaseURL(Base);
    { K63 真流式开关：CODE888_OPENAI_STREAM=1 → SSE 活流出站（边读边解） }
    if GetEnv('CODE888_OPENAI_STREAM') = '1' then
      (Result as TOpenAICompatProvider).SetStream(True);
    Exit;
  end;
  if ProviderRegistered('fake') then
    Exit(ResolveProvider('fake'));
  EnsureFakeRegistered;
  Result := ResolveProvider('fake');
end;

end.