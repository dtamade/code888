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

uses
  nextpas.core.base;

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

type
  TOpencodeMcpServer = record
    Name: string;
    Command: string;
    Args: TStringArray;
    Env: TStringArray;
  end;
  TOpencodeMcpArray = array of TOpencodeMcpServer;
  TOpencodeMcpStats = record
    Total: Integer;
    Local: Integer;
    Remote: Integer;
    Disabled: Integer;
    Invalid: Integer;
  end;

{ 读 OpenCode `mcp` 对象里的 **local/stdio** server（remote 无法用 code888
  当前 transport 表达，计入 Remote 并跳过；enabled=false 计入 Disabled）。
  无 mcp 对象 = 成功且空表。Bad JSON = False + AErr。 }
function DiscoverOpencodeMcp(out AServers: TOpencodeMcpArray;
  out AStats: TOpencodeMcpStats; out AErr: string): Boolean;

{ 单条 → `mcp.servers` 数组项 JSON（name/transport=stdio/command/args/env）。 }
function OpencodeMcpServerJson(const AServer: TOpencodeMcpServer): string;

implementation

uses
  nextpas.core.fs,
  nextpas.core.fs.base,
  nextpas.core.json,
  nextpas.core.json.builder,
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

function OpencodeMcpServerJson(const AServer: TOpencodeMcpServer): string;
var
  B: IJsonBuilder;
  I, LEq: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('name'); B.Str(AServer.Name);
  B.Key('transport'); B.Str('stdio');
  B.Key('command'); B.Str(AServer.Command);
  B.Key('args'); B.BeginArray;
  for I := 0 to High(AServer.Args) do
    B.Str(AServer.Args[I]);
  B.EndArray;
  { mcp.servers.env 是对象（K=V 数组只在本单元内部传递）。 }
  B.Key('env'); B.BeginObject;
  for I := 0 to High(AServer.Env) do
  begin
    LEq := Pos('=', AServer.Env[I]);
    if LEq > 1 then
    begin
      B.Key(Copy(AServer.Env[I], 1, LEq - 1));
      B.Str(Copy(AServer.Env[I], LEq + 1, High(Integer)));
    end;
  end;
  B.EndObject;
  B.EndObject;
  Result := B.ToString;
end;

function ReadStringList(const AValue: TJsonValue;
  out AItems: TStringArray): Boolean;
var
  Item: TJsonValue;
  N: Integer;
begin
  AItems := nil;
  Result := False;
  if not AValue.IsArray then
    Exit;
  N := 0;
  SetLength(AItems, Integer(AValue.ArrayLen));
  Item := AValue.ArrayFirst;
  while Item.IsValid do
  begin
    if Item.Kind <> jnkString then
      Exit(False);
    AItems[N] := Item.AsStr.ToString;
    Inc(N);
    Item := Item.ArrayNext;
  end;
  SetLength(AItems, N);
  Result := True;
end;

function DiscoverOpencodeMcp(out AServers: TOpencodeMcpArray;
  out AStats: TOpencodeMcpStats; out AErr: string): Boolean;
var
  Text, LName, LType: string;
  Doc: IJsonDocument;
  Root, Mcp, S, Command, Env, EnvVal: TJsonValue;
  I, J, K, N: Integer;
  Args: TStringArray;
  EName: string;
begin
  AServers := nil;
  AStats := Default(TOpencodeMcpStats);
  AErr := '';
  if not FileExists(OpencodeConfigPath) then
  begin
    AErr := 'no opencode config at ' + OpencodeConfigPath;
    Exit(False);
  end;
  try
    Text := ReadFileText(OpencodeConfigPath);
  except
    AErr := 'cannot read ' + OpencodeConfigPath;
    Exit(False);
  end;
  Doc := JsonParse(Text);
  if Doc.HasError then
  begin
    AErr := 'opencode config is not valid JSON';
    Exit(False);
  end;
  Root := Doc.Root;
  Mcp := Root.ObjectGet('mcp');
  if (not Mcp.IsValid) or (not Mcp.IsObject) then
    Exit(True);
  N := 0;
  for I := 0 to Integer(Mcp.ObjectLen) - 1 do
  begin
    LName := Mcp.ObjectKeyAt(UInt32(I)).ToString;
    S := Mcp.ObjectValueAt(I);
    Inc(AStats.Total);
    if (not S.IsValid) or (not S.IsObject) then
    begin
      Inc(AStats.Invalid);
      Continue;
    end;
    Env := S.ObjectGet('enabled');
    if Env.IsValid and (Env.Kind = jnkBool) and (not Env.AsBool) then
    begin
      Inc(AStats.Disabled);
      Continue;
    end;
    LType := LowerCase(JsonStrField(S, 'type'));
    if LType = 'remote' then
    begin
      Inc(AStats.Remote);
      Continue;
    end;
    if (LType <> '') and (LType <> 'local') then
    begin
      Inc(AStats.Invalid);
      Continue;
    end;
    Command := S.ObjectGet('command');
    if not ReadStringList(Command, Args) or (Length(Args) = 0) or
      (Args[0] = '') then
    begin
      Inc(AStats.Invalid);
      Continue;
    end;
    SetLength(AServers, N + 1);
    AServers[N] := Default(TOpencodeMcpServer);
    AServers[N].Name := LName;
    AServers[N].Command := Args[0];
    SetLength(AServers[N].Args, Length(Args) - 1);
    for J := 1 to High(Args) do
      AServers[N].Args[J - 1] := Args[J];
    Env := S.ObjectGet('environment');
    if (not Env.IsValid) or (not Env.IsObject) then
      Env := S.ObjectGet('env');
    if Env.IsValid and Env.IsObject then
    begin
      SetLength(AServers[N].Env, Integer(Env.ObjectLen));
      J := 0;
      for K := 0 to Integer(Env.ObjectLen) - 1 do
      begin
        EName := Env.ObjectKeyAt(UInt32(K)).ToString;
        EnvVal := Env.ObjectValueAt(UInt32(K));
        if EnvVal.IsValid and (EnvVal.Kind = jnkString) then
        begin
          AServers[N].Env[J] := EName + '=' + EnvVal.AsStr.ToString;
          Inc(J);
        end;
      end;
      SetLength(AServers[N].Env, J);
    end;
    Inc(AStats.Local);
    Inc(N);
  end;
  Result := True;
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
