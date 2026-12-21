unit code888.cli.opencode;

{**
 * R185：读取 OpenCode 的 provider/model/baseURL —— 发现与导入共用单源。
 *
 * 只读、不打印密钥：`DiscoverOpencodeEndpoint` 只返回结构化结果；`ApiKey`
 * 已做引用解析（`$VAR` / `{env:VAR}` → 环境变量；`{file:...}` 等不支持形式
 * 返回空），调用方决定是否写入 0600 secret store。
 *
 * 支持 OpenCode 的两种 provider 形状：
 *   "provider": { "<name>": { "options": { "baseURL": ... } } }
 *   "provider": { "<name>": { "settings": { "baseURL": ... } } }
 * 以及 `base_url` 兼容键。native provider（无 baseURL）不算可导入。
 *}

{$I nextpas.core.settings.inc}

interface

type
  TOpencodeEndpoint = record
    Provider: string;
    ModelId: string;
    BaseURL: string;
    ApiKey: string;
    SourcePath: string;
  end;

function OpencodeConfigPath: string;

{ False + AErr = 无配置/坏 JSON/缺 model/缺 provider/缺 baseURL。
  成功时 AEp.ModelId 已去掉 "<provider>/" 前缀。 }
function DiscoverOpencodeEndpoint(out AEp: TOpencodeEndpoint;
  out AErr: string): Boolean;

{ 字面 key 原样返回；`$VAR` / `{env:VAR}` 解析环境变量（未设置返回空）；
  `{file:...}` 等未知引用返回空，绝不把引用文本当密钥。 }
function ResolveOpencodeKey(const AValue: string): string;

implementation

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.fs.base,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.os.env,
  nextpas.core.path,
  nextpas.core.text.conv;

function JsonStrField(const AObj: TJsonValue; const AKey: string): string;
var
  V: TJsonValue;
begin
  Result := '';
  if not AObj.IsObject then
    Exit;
  V := AObj.ObjectGet(AKey);
  if V.IsValid and (V.Kind = jnkString) then
    Result := V.AsStr.ToString;
end;

function OpencodeConfigPath: string;
var
  BaseDir: string;
begin
  BaseDir := GetEnv('XDG_CONFIG_HOME');
  if BaseDir = '' then
    BaseDir := PathJoinN([GetEnv('HOME'), '.config']);
  Result := PathJoinN([BaseDir, 'opencode', 'opencode.json']);
end;

function ResolveOpencodeKey(const AValue: string): string;
var
  L: string;
begin
  Result := Trim(AValue);
  if Result = '' then
    Exit;
  if Result[1] = '$' then
    Exit('');
  if Pos('{env:', Result) = 1 then
  begin
    L := Copy(Result, 6, High(Integer));
    if (L <> '') and (L[Length(L)] = '}') then
      L := Copy(L, 1, Length(L) - 1);
    Exit(Trim(GetEnv(L)));
  end;
  if Result[1] = '{' then
    Exit('');
end;

function DiscoverOpencodeEndpoint(out AEp: TOpencodeEndpoint;
  out AErr: string): Boolean;
var
  Text, Model: string;
  Doc: IJsonDocument;
  Root, Providers, P, Settings: TJsonValue;
  Slash: Integer;
begin
  AEp := Default(TOpencodeEndpoint);
  AErr := '';
  AEp.SourcePath := OpencodeConfigPath;
  if not FileExists(AEp.SourcePath) then
  begin
    AErr := 'no opencode config at ' + AEp.SourcePath;
    Exit(False);
  end;
  try
    Text := ReadFileText(AEp.SourcePath);
  except
    AErr := 'cannot read ' + AEp.SourcePath;
    Exit(False);
  end;
  Doc := JsonParse(Text);
  if Doc.HasError then
  begin
    AErr := 'opencode config is not valid JSON';
    Exit(False);
  end;
  Root := Doc.Root;
  Model := Trim(JsonStrField(Root, 'model'));
  if Model = '' then
  begin
    AErr := 'opencode config has no model';
    Exit(False);
  end;
  Slash := Pos('/', Model);
  if Slash > 0 then
  begin
    AEp.Provider := Copy(Model, 1, Slash - 1);
    AEp.ModelId := Copy(Model, Slash + 1, High(Integer));
  end
  else
    AEp.ModelId := Model;
  Providers := Root.ObjectGet('providers');
  if not Providers.IsValid or (not Providers.IsObject) then
    Providers := Root.ObjectGet('provider');
  if not Providers.IsValid or (not Providers.IsObject) then
  begin
    AErr := 'opencode config has no providers object';
    Exit(False);
  end;
  if AEp.Provider = '' then
    AEp.Provider := 'openai_compat';
  P := Providers.ObjectGet(AEp.Provider);
  if not P.IsValid or (not P.IsObject) then
  begin
    AErr := 'opencode provider "' + AEp.Provider + '" not found';
    Exit(False);
  end;
  Settings := P.ObjectGet('settings');
  if not Settings.IsValid or (not Settings.IsObject) then
    Settings := P.ObjectGet('options');
  AEp.BaseURL := JsonStrField(Settings, 'baseURL');
  if AEp.BaseURL = '' then
    AEp.BaseURL := JsonStrField(Settings, 'base_url');
  if AEp.BaseURL = '' then
    AEp.BaseURL := JsonStrField(P, 'baseURL');
  if AEp.BaseURL = '' then
    AEp.BaseURL := JsonStrField(P, 'base_url');
  if AEp.BaseURL = '' then
  begin
    AErr := 'opencode provider "' + AEp.Provider + '" has no baseURL';
    Exit(False);
  end;
  AEp.ApiKey := JsonStrField(Settings, 'apiKey');
  if AEp.ApiKey = '' then
    AEp.ApiKey := JsonStrField(Settings, 'api_key');
  if AEp.ApiKey = '' then
    AEp.ApiKey := JsonStrField(P, 'apiKey');
  AEp.ApiKey := ResolveOpencodeKey(AEp.ApiKey);
  Result := True;
end;

end.
