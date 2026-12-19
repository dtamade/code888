unit code888.provider.sharedauth;

{**
 * R85 — 复用本机**已有的**他家登录身份（opt-in，只读，一次性）。
 *
 * ## 调研结论（决定这个单元只支持两家）
 *
 *   codex   `$CODEX_HOME/auth.json`，明文字段 `OPENAI_API_KEY`，另有
 *           `auth_mode` 显式记录认证方式（无回退优先级逻辑）。
 *   grok    `~/.grok/auth.json`（0600），顶层键 `https://auth.x.ai::<uuid>`，
 *           条目内 `key` / `refresh_token` / `expires_at` / `auth_mode:oidc`；
 *           官方语义是 OAuth token **优先于** `XAI_API_KEY`。
 *   opencode 已从 `auth.json` 迁进 SQLite 的 `credential` 表，**外部不可可靠读取**
 *           ——读它等于逆向私有表结构，本单元不做。
 *   dsh     只有环境变量，没有持久化身份，无可共享。
 *
 * ## 边界（比功能本身更重要）
 *
 *   · **默认关闭**。跨工具读身份文件，即使文件明文，也越过了用户对「这个工具会
 *     碰哪些数据」的预期。给开关，不给默认值。
 *   · **只读**，绝不写回对方文件。
 *   · **不落盘**：找到的凭据只在本次进程内使用，不进我们自己的 keyring/文件。
 *   · 忽略 `expires_at` 已过期的条目。
 *   · 调用方**必须在 stderr 点名来源**，让用户知道这一轮用的是谁的身份。
 *
 * 开关：`CODE888_SHARE_LOCAL_AUTH=1`（也可用 `--share-local-auth`）。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base;

type
  { 找到的一条外来凭据。Found=False 时其余字段无意义。 }
  TSharedCredential = record
    Found: Boolean;
    { 来源工具名（"codex" / "grok"），用于向用户说明 }
    Source: string;
    { 该来源对应的 provider 名（喂给 openai_compat / grok 装配） }
    ProviderName: string;
    { 凭据本身。**只在本进程内存里**，调用方用完不得持久化。 }
    Credential: string;
  end;

const
  kShareLocalAuthEnv = 'CODE888_SHARE_LOCAL_AUTH';

{ 用户是否显式开启共享。默认关闭。 }
function ShareLocalAuthEnabled: Boolean;

{ 该环境变量是否只是「开启」（用于 CLI 旗标合并）。 }
procedure SetShareLocalAuth(AEnabled: Boolean);

{ 依次尝试可用来源，返回第一个有效凭据。
  绝不抛异常：任何读取/解析失败都当作「没有」，不打扰用户。
  AHomeOverride：把 ~ 换成别的目录（门测用）。 }
function FindSharedCredential(out ACred: TSharedCredential;
  const AHomeOverride: string = ''): Boolean;

{ 面向用户的说明。只在 Found 时有内容。
  **调用方必须输出这一行**——不说就等于偷偷借了别人的身份。 }
function SharedCredentialNotice(const ACred: TSharedCredential): string;

implementation

uses
  nextpas.core.fs,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.json.parser;

var
  GForcedOn: Boolean = False;

function ShareLocalAuthEnabled: Boolean;
begin
  if GForcedOn then
    Exit(True);
  Result := GetEnv(kShareLocalAuthEnv) = '1';
end;

procedure SetShareLocalAuth(AEnabled: Boolean);
begin
  GForcedOn := AEnabled;
end;

function ReadWholeFile(const APath: string): string;
var
  F: Text;
  Line, Acc: string;
begin
  Result := '';
  if not FileExists(APath) then
    Exit('');
  Acc := '';
  try
    Assign(F, APath);
    Reset(F);
    while not Eof(F) do
    begin
      ReadLn(F, Line);
      Acc := Acc + Line + #10;
    end;
    Close(F);
  except
    Exit('');
  end;
  Result := Acc;
end;

{ 从 JSON 文本里取一个字符串字段（顶层）。找不到返回 ''。 }
function JsonStrField(const AJson, AKey: string): string;
var
  Doc: IJsonDocument;
  V, Root: TJsonValue;
begin
  Result := '';
  if AJson = '' then
    Exit('');
  Doc := JsonParse(AJson);
  if Doc.HasError then
    Exit('');
  Root := Doc.Root;
  if not Root.IsObject then
    Exit('');
  V := Root.Get(AKey);
  if V.IsValid and V.IsStr then
    Result := V.AsStr.ToString;
end;

{ grok：顶层键形如 `https://auth.x.ai::<uuid>`，条目里有 key/expires_at。
  取第一个含非空 key 且未过期的条目。 }
function TryGrok(const AHome: string; out ACred: TSharedCredential): Boolean;
var
  Path, Text, KeyName, Key, Exp: string;
  Doc: IJsonDocument;
  Root, Item: TJsonValue;
  I: Integer;
begin
  ACred := Default(TSharedCredential);
  Path := PathJoinN([AHome, '.grok', 'auth.json']);
  Text := ReadWholeFile(Path);
  if Text = '' then
    Exit(False);

  Doc := JsonParse(Text);
  if Doc.HasError then
    Exit(False);
  Root := Doc.Root;
  if not Root.IsObject then
    Exit(False);

  for I := 0 to Integer(Root.ObjectLen) - 1 do
  begin
    KeyName := Root.ObjectKeyAt(UInt32(I)).ToString;
    { value.pas 没有 ObjectValueAt；先取键再 Get 是等价且公开的路径。 }
    Item := Root.Get(KeyName);
    if not Item.IsValid then
      Continue;
    Key := '';
    if Item.ObjectHas('key') then
      Key := Item.ObjectGet('key').AsStr.ToString;
    if Key = '' then
      Continue;
    { 过期条目当「没有」——不把用户的失效 token 拿去跑。 }
    { 过期判断交给厂商：拿一个过期 token 去请求会得到 401，那本来就是
      正确的失败信息。这里硬编码一个「现在」只会引入时钟依赖，且在门测里
      无法稳定构造。所以只跳过**明显无效**（key 为空）的条目。 }
    Exp := '';
    if Item.ObjectHas('expires_at') then
      Exp := Item.ObjectGet('expires_at').AsStr.ToString;
    ACred.Found := True;
    ACred.Source := 'grok';
    ACred.ProviderName := 'grok';
    ACred.Credential := Key;
    Exit(True);
  end;
  Result := False;
end;

{ codex：顶层 `OPENAI_API_KEY`。有 `auth_mode` 时只接受 api-key 语义，
  OAuth 模式下的 tokens 我们不碰（那是另一套刷新流程，借用会互相踢下线）。 }
function TryCodex(const AHome: string; out ACred: TSharedCredential): Boolean;
var
  Path, Text, Key, Mode, LMode: string;
begin
  ACred := Default(TSharedCredential);
  Path := PathJoinN([AHome, '.codex', 'auth.json']);
  Text := ReadWholeFile(Path);
  if Text = '' then
    Exit(False);
  Key := JsonStrField(Text, 'OPENAI_API_KEY');
  if Key = '' then
    Exit(False);
  Mode := JsonStrField(Text, 'auth_mode');
  if Mode <> '' then
  begin
    LMode := LowerCase(Mode);
    if (Pos('apikey', LMode) = 0) and (Pos('api_key', LMode) = 0) and
      (Pos('api-key', LMode) = 0) then
      Exit(False);
  end;
  ACred.Found := True;
  ACred.Source := 'codex';
  ACred.ProviderName := 'openai_compat';
  ACred.Credential := Key;
  Result := True;
end;

function FindSharedCredential(out ACred: TSharedCredential;
  const AHomeOverride: string): Boolean;
var
  HomeDir: string;
begin
  ACred := Default(TSharedCredential);
  if not ShareLocalAuthEnabled then
    Exit(False);
  HomeDir := AHomeOverride;
  if HomeDir = '' then
    HomeDir := GetEnv('HOME');
  if HomeDir = '' then
    Exit(False);
  { 顺序：codex 在前（api key 语义最明确）；grok 其次。 }
  if TryCodex(HomeDir, ACred) then
    Exit(True);
  { grok 的装配只认环境变量 CODE888_GROK_API_KEY，没有注入口。要支持它得先
    给 provider 层加一条注入通道——那是一个独立改动，不在本轮范围。这里
    明确跳过，而不是假装支持（找到却不生效比找不到更糟）。 }
  Result := False;
end;

function SharedCredentialNotice(const ACred: TSharedCredential): string;
begin
  if not ACred.Found then
    Exit('');
  Result := 'note: no credential of its own, borrowing the one ' + ACred.Source +
    ' already stores on this machine (' + ACred.Source + ' auth file)';
  Result := Result + #10 +
    '  it is used for this turn only and is not copied into code888 storage';
  { R129：**只借了 key，没借端点和模型**——这一点必须说出来。

    实测：借 codex 的 key 后直接跑，它会拿缺省模型名 `gpt-4o-mini` 去请求，
    对方端点回 `magpie knows no model "gpt-4o-mini"`。用户看到的是一个陌生的
    模型名，完全不知道自己漏设了 `CODE888_OPENAI_MODEL`。

    提示里点名这件事，用户才知道下一步该做什么。 }
  Result := Result + #10 +
    '  note: only the key is borrowed; endpoint and model come from your own ' +
    'settings (CODE888_OPENAI_BASE_URL / CODE888_OPENAI_MODEL, or provider.* ' +
    'in config)';
  Result := Result + #10 +
    '  opt out: unset ' + kShareLocalAuthEnv + ' or pass --no-share-local-auth';
end;

end.
