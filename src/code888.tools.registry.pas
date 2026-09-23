unit code888.tools.registry;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  code888.protocol,
  code888.workspace.permission,
  code888.tools.base;

type
  TToolRegistry = class
  strict private
    FItems: array of TToolEntry;
  public
    function Count: Integer;
    function RegisterCap(const AName, ADescription: string;
      const AInputSchema: TOwnedJson; AClass: TPermissionClass;
      ASide: TSideEffect; AInvoke: TToolInvoke;
      const ACapabilities: TToolCapabilities): Boolean;
    function FindInvoke(const AName: string): TToolInvoke;
    function FindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
    function ListNames: TStringArray;
    function ListSpecs: TToolSpecArray;
    procedure Clear;
    { K6.1 三字段（taxonomy/version/persistence；注册签名不动；
      未注册名 False；空串/false 即清除标签） }
    function SetMeta(const AName, ATaxonomy, AVersion: string;
      APersisted: Boolean): Boolean;
    function GetMeta(const AName: string; out ATaxonomy, AVersion: string;
      out APersisted: Boolean): Boolean;
  end;

{ K122: 显式多实例隔离 }
function CreateToolRegistry: TToolRegistry;
function FreeToolRegistry(var AReg: TToolRegistry): Boolean;

{ 默认单例薄委托（私有化封装：实现区 strict private var，无单元 var 裸露） }
function RegistryRegisterCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
function RegistryFindInvoke(const AName: string): TToolInvoke;
function RegistryFindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
function RegistryListNames: TStringArray;
function RegistryListSpecs: TToolSpecArray;
procedure RegistryClear;
function GetDefaultRegistry: TToolRegistry;
{ K6.1 三字段默认单例委托 }
function RegistrySetMeta(const AName, ATaxonomy, AVersion: string;
  APersisted: Boolean): Boolean;
function RegistryGetMeta(const AName: string; out ATaxonomy, AVersion: string;
  out APersisted: Boolean): Boolean;

implementation

uses
  nextpas.core.json.builder;

var
  { 刀 81 私有化：默认单例仅本单元实现区可见，非单元 var 裸露；
    free 函数薄委托到此，外部无法直接篡改跨会话污染 }
  GDefault: TToolRegistry = nil;

function CreateToolRegistry: TToolRegistry;
begin
  Result := TToolRegistry.Create;
end;

function FreeToolRegistry(var AReg: TToolRegistry): Boolean;
begin
  if AReg = nil then Exit(False);
  AReg.Free;
  AReg := nil;
  Result := True;
end;

function TToolRegistry.Count: Integer;
begin
  Result := Length(FItems);
end;

function TToolRegistry.RegisterCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
var
  I: Integer;
  Spec: TToolSpec;
  Err: string;
begin
  if AName = '' then Exit(False);
  if not Assigned(AInvoke) then Exit(False);
  Spec := MakeToolSpecCap(AName, ADescription, AInputSchema, AClass, ASide,
    teDirect, ACapabilities);
  if not ValidateToolSpec(Spec, Err) then Exit(False);
  for I := 0 to High(FItems) do
    if FItems[I].Name = AName then
    begin
      FItems[I].Spec := Spec;
      FItems[I].Invoke := AInvoke;
      Exit(True);
    end;
  SetLength(FItems, Length(FItems) + 1);
  FItems[High(FItems)].Name := AName;
  FItems[High(FItems)].Spec := Spec;
  FItems[High(FItems)].Invoke := AInvoke;
  Result := True;
end;

function TToolRegistry.FindInvoke(const AName: string): TToolInvoke;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I].Name = AName then Exit(FItems[I].Invoke);
  Result := nil;
end;

function TToolRegistry.FindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I].Name = AName then
    begin
      ASpec := FItems[I].Spec;
      Exit(True);
    end;
  Result := False;
end;

function TToolRegistry.ListNames: TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(FItems));
  for I := 0 to High(FItems) do Result[I] := FItems[I].Name;
end;

function TToolRegistry.ListSpecs: TToolSpecArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(FItems));
  for I := 0 to High(FItems) do Result[I] := FItems[I].Spec;
end;

procedure TToolRegistry.Clear;
begin
  SetLength(FItems, 0);
end;

function TToolRegistry.SetMeta(const AName, ATaxonomy, AVersion: string;
  APersisted: Boolean): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I].Name = AName then
    begin
      FItems[I].Taxonomy := ATaxonomy;
      FItems[I].Version := AVersion;
      FItems[I].Persisted := APersisted;
      Exit(True);
    end;
  Result := False;
end;

function TToolRegistry.GetMeta(const AName: string; out ATaxonomy,
  AVersion: string; out APersisted: Boolean): Boolean;
var
  I: Integer;
begin
  for I := 0 to High(FItems) do
    if FItems[I].Name = AName then
    begin
      ATaxonomy := FItems[I].Taxonomy;
      AVersion := FItems[I].Version;
      APersisted := FItems[I].Persisted;
      Exit(True);
    end;
  ATaxonomy := '';
  AVersion := '';
  APersisted := False;
  Result := False;
end;

function RegistryRegisterCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
begin
  Result := GDefault.RegisterCap(AName, ADescription, AInputSchema, AClass, ASide, AInvoke, ACapabilities);
end;

function RegistryFindInvoke(const AName: string): TToolInvoke;
begin
  Result := GDefault.FindInvoke(AName);
end;

function RegistryFindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
begin
  Result := GDefault.FindSpec(AName, ASpec);
end;

function RegistryListNames: TStringArray;
begin
  Result := GDefault.ListNames;
end;

function RegistryListSpecs: TToolSpecArray;
begin
  Result := GDefault.ListSpecs;
end;

procedure RegistryClear;
begin
  GDefault.Clear;
end;

function GetDefaultRegistry: TToolRegistry;
begin
  Result := GDefault;
end;

function RegistrySetMeta(const AName, ATaxonomy, AVersion: string;
  APersisted: Boolean): Boolean;
begin
  Result := GDefault.SetMeta(AName, ATaxonomy, AVersion, APersisted);
end;

function RegistryGetMeta(const AName: string; out ATaxonomy, AVersion: string;
  out APersisted: Boolean): Boolean;
begin
  Result := GDefault.GetMeta(AName, ATaxonomy, AVersion, APersisted);
end;

initialization
  GDefault := TToolRegistry.Create;

finalization
  GDefault.Free;
  GDefault := nil;

end.
