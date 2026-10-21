unit code888.tools.mcp.config;

{**
 * tools.mcp.config — mcp.servers 配置面单源（T-24）。
 *
 * JSON 数组，每项：
 *   name      必填，server 命名（McpCheckName 单源）
 *   transport 可选，'' / 'stdio'（当前唯一实现；其它值 fail-fast）
 *   command   必填，stdio 拉起命令（可含空格参数，Args 追加在后）
 *   args      可选，字符串数组
 *   env       可选，字符串对象（POSIX K=V；键限 [A-Za-z_][A-Za-z0-9_]*）
 *   allowlist 可选，工具名数组（空/缺省 = 全放行；非空 = 精确白名单）
 *
 * 语义：空串 = 未配置（成功零成本）；'[]' = 显式空（清空已装配 server）。
 * 非法配置 fail-fast：错误串带 mcp.servers[<index>] 与 name，便于定位。
 * 纯解析：不拉起进程、不触 store；执行侧见 tools.mcp.runtime。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.tools.mcp.store;

const
  { 配置面硬帽：防止单次配置把启动装配拖成不可控（64 server 足够）。 }
  kMcpConfigMaxServers = 64;

type
  TMcpConfigDef = record
    Name: string;
    Transport: string;
    Command: string;
    Args: TStringArray;
    Env: TStringArray;
    Allowlist: TStringArray;
  end;
  TMcpConfigDefArray = array of TMcpConfigDef;

{ 空串 = 成功且 ADefs=nil；'[]' = 成功且 ADefs=nil（调用方按空数组清空）。 }
function McpParseServers(const AJson: string;
  out ADefs: TMcpConfigDefArray; out AErr: string): Boolean;

{ 单条校验（runtime/CLI 复用；AIndex < 0 表示不带上标）。 }
function McpValidateServerDef(const ADef: TMcpConfigDef; AIndex: Integer;
  out AErr: string): Boolean;

function McpAdmissionErrorText(AErr: TMcpAdmissionError): string;

implementation

uses
  nextpas.core.text.conv;

function McpAdmissionErrorText(AErr: TMcpAdmissionError): string;
begin
  case AErr of
    maeEmpty: Result := 'name is empty';
    maeBadCharset: Result := 'name has invalid characters (allowed: A-Z a-z 0-9 _ - .)';
    maeTooLong: Result := 'name is too long';
    maeHasDoubleUnderscore: Result := 'name must not contain "__"';
  else
    Result := 'name is invalid';
  end;
end;

function ServerNameValid(const AName: string; out AErr: string): Boolean;
var
  LAdm: TMcpAdmissionError;
begin
  AErr := '';
  if not McpCheckName(AName, 'probe', LAdm) then
  begin
    AErr := McpAdmissionErrorText(LAdm);
    Exit(False);
  end;
  Result := True;
end;

function ToolNameValid(const AServer, ATool: string;
  out AErr: string): Boolean;
var
  LAdm: TMcpAdmissionError;
begin
  AErr := '';
  if not McpCheckName(AServer, ATool, LAdm) then
  begin
    AErr := 'tool name "' + ATool + '": ' + McpAdmissionErrorText(LAdm);
    Exit(False);
  end;
  Result := True;
end;

function EnvKeyValid(const AKey: string): Boolean;
var
  I: Integer;
begin
  if AKey = '' then
    Exit(False);
  case AKey[1] of
    'A'..'Z', 'a'..'z', '_': ;
  else
    Exit(False);
  end;
  for I := 2 to Length(AKey) do
    case AKey[I] of
      'A'..'Z', 'a'..'z', '0'..'9', '_': ;
    else
      Exit(False);
    end;
  Result := True;
end;

function IsKnownField(const AName: string): Boolean;
begin
  Result := (AName = 'name') or (AName = 'transport') or
    (AName = 'command') or (AName = 'args') or (AName = 'env') or
    (AName = 'allowlist');
end;

function ReadStringArray(const AValue: TJsonValue; const APath: string;
  out AItems: TStringArray; out AErr: string): Boolean;
var
  Item: TJsonValue;
  N: Integer;
begin
  AItems := nil;
  AErr := '';
  if not AValue.IsArray then
  begin
    AErr := APath + ' must be an array of strings';
    Exit(False);
  end;
  N := 0;
  Item := AValue.ArrayFirst;
  while Item.IsValid do
  begin
    if not Item.IsStr then
    begin
      AErr := APath + '[' + IntToStr(N) + '] must be a string';
      Exit(False);
    end;
    SetLength(AItems, N + 1);
    AItems[N] := Item.AsStr.ToString;
    Inc(N);
    Item := Item.ArrayNext;
  end;
  Result := True;
end;

procedure SortStrings(var AItems: TStringArray);
var
  I, J: Integer;
  L: string;
begin
  for I := 1 to High(AItems) do
  begin
    L := AItems[I];
    J := I - 1;
    while (J >= 0) and (AItems[J] > L) do
    begin
      AItems[J + 1] := AItems[J];
      Dec(J);
    end;
    AItems[J + 1] := L;
  end;
end;

function ReadEnvObject(const AValue: TJsonValue; const APath: string;
  out AEnv: TStringArray; out AErr: string): Boolean;
var
  I, N: Integer;
  LKey, LVal: string;
begin
  AEnv := nil;
  AErr := '';
  if not AValue.IsObject then
  begin
    AErr := APath + ' must be an object of string values';
    Exit(False);
  end;
  N := 0;
  for I := 0 to Integer(AValue.ObjectLen) - 1 do
  begin
    LKey := AValue.ObjectKeyAt(UInt32(I)).ToString;
    if not EnvKeyValid(LKey) then
    begin
      AErr := APath + ' has invalid env key "' + LKey + '"';
      Exit(False);
    end;
    if not AValue.ObjectValueAt(UInt32(I)).IsStr then
    begin
      AErr := APath + '.' + LKey + ' must be a string';
      Exit(False);
    end;
    LVal := AValue.ObjectValueAt(UInt32(I)).AsStr.ToString;
    SetLength(AEnv, N + 1);
    AEnv[N] := LKey + '=' + LVal;
    Inc(N);
  end;
  SortStrings(AEnv);
  Result := True;
end;

function McpValidateServerDef(const ADef: TMcpConfigDef; AIndex: Integer;
  out AErr: string): Boolean;
var
  LPrefix, LNameErr: string;
  I: Integer;
begin
  AErr := '';
  if AIndex >= 0 then
    LPrefix := 'mcp.servers[' + IntToStr(AIndex) + ']'
  else
    LPrefix := 'mcp.servers';
  if ADef.Name = '' then
  begin
    AErr := LPrefix + ': name is required';
    Exit(False);
  end;
  if not ServerNameValid(ADef.Name, LNameErr) then
  begin
    AErr := LPrefix + ' (name="' + ADef.Name + '"): ' + LNameErr;
    Exit(False);
  end;
  LPrefix := LPrefix + ' (name="' + ADef.Name + '")';
  if (ADef.Transport <> '') and (ADef.Transport <> 'stdio') then
  begin
    AErr := LPrefix + ': unsupported transport "' + ADef.Transport +
      '" (only stdio is implemented)';
    Exit(False);
  end;
  if ADef.Command = '' then
  begin
    AErr := LPrefix + ': command is required for stdio transport';
    Exit(False);
  end;
  for I := 0 to High(ADef.Allowlist) do
    if not ToolNameValid(ADef.Name, ADef.Allowlist[I], AErr) then
    begin
      AErr := LPrefix + ': ' + AErr;
      Exit(False);
    end;
  Result := True;
end;

function ParseOne(const AValue: TJsonValue; AIndex: Integer;
  out ADef: TMcpConfigDef; out AErr: string): Boolean;
var
  LPrefix: string;
  V, Item: TJsonValue;
  I: Integer;
  LField: string;
begin
  ADef := Default(TMcpConfigDef);
  AErr := '';
  LPrefix := 'mcp.servers[' + IntToStr(AIndex) + ']';
  if not AValue.IsObject then
  begin
    AErr := LPrefix + ' must be an object';
    Exit(False);
  end;
  for I := 0 to Integer(AValue.ObjectLen) - 1 do
  begin
    LField := AValue.ObjectKeyAt(UInt32(I)).ToString;
    if not IsKnownField(LField) then
    begin
      AErr := LPrefix + ': unknown field "' + LField + '"';
      Exit(False);
    end;
  end;
  V := AValue.Get('name');
  if (not V.IsValid) or (not V.IsStr) then
  begin
    AErr := LPrefix + ': name is required and must be a string';
    Exit(False);
  end;
  ADef.Name := V.AsStr.ToString;
  LPrefix := LPrefix + ' (name="' + ADef.Name + '")';
  V := AValue.Get('transport');
  if V.IsValid then
  begin
    if not V.IsStr then
    begin
      AErr := LPrefix + ': transport must be a string';
      Exit(False);
    end;
    ADef.Transport := LowerCase(Trim(V.AsStr.ToString));
  end;
  V := AValue.Get('command');
  if V.IsValid then
  begin
    if not V.IsStr then
    begin
      AErr := LPrefix + ': command must be a string';
      Exit(False);
    end;
    ADef.Command := Trim(V.AsStr.ToString);
  end;
  V := AValue.Get('args');
  if V.IsValid then
    if not ReadStringArray(V, LPrefix + '.args', ADef.Args, AErr) then
      Exit(False);
  V := AValue.Get('env');
  if V.IsValid then
    if not ReadEnvObject(V, LPrefix + '.env', ADef.Env, AErr) then
      Exit(False);
  V := AValue.Get('allowlist');
  if V.IsValid then
    if not ReadStringArray(V, LPrefix + '.allowlist', ADef.Allowlist, AErr) then
      Exit(False);
  if not McpValidateServerDef(ADef, AIndex, AErr) then
    Exit(False);
  Result := True;
end;

function McpParseServers(const AJson: string;
  out ADefs: TMcpConfigDefArray; out AErr: string): Boolean;
var
  LText: string;
  Doc: IJsonDocument;
  Root, Item: TJsonValue;
  N, I: Integer;
  LDef: TMcpConfigDef;
begin
  ADefs := nil;
  AErr := '';
  LText := Trim(AJson);
  if LText = '' then
    Exit(True);
  Doc := JsonParse(LText);
  if Doc.HasError then
  begin
    AErr := 'mcp.servers: invalid JSON: ' + Doc.Error.Message.ToString;
    Exit(False);
  end;
  Root := Doc.Root;
  if not Root.IsArray then
  begin
    AErr := 'mcp.servers: expected a JSON array';
    Exit(False);
  end;
  if Integer(Root.ArrayLen) > kMcpConfigMaxServers then
  begin
    AErr := 'mcp.servers: at most ' + IntToStr(kMcpConfigMaxServers) +
      ' servers are supported';
    Exit(False);
  end;
  N := 0;
  Item := Root.ArrayFirst;
  while Item.IsValid do
  begin
    if not ParseOne(Item, N, LDef, AErr) then
      Exit(False);
    for I := 0 to High(ADefs) do
      if ADefs[I].Name = LDef.Name then
      begin
        AErr := 'mcp.servers[' + IntToStr(N) + '] (name="' + LDef.Name +
          '"): duplicate server name';
        Exit(False);
      end;
    SetLength(ADefs, N + 1);
    ADefs[N] := LDef;
    Inc(N);
    Item := Item.ArrayNext;
  end;
  Result := True;
end;

end.
