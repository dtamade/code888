unit code888.tools.registry;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.sync,
  code888.protocol,
  code888.workspace.permission,
  code888.tools.base;

type
  TToolRegistry = class
  strict private
    FItems: array of TToolEntry;
    { 并发守卫：runtime turn 与 subagent 并发读写 FItems；递归锁因
      Require* 委托 Find* 需同线程重入 }
    FMu: INativeMutex;
  public
    constructor Create;
    destructor Destroy; override;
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
    { p1-registry-guard：实例侧具名守卫（缺失带工具名与原因字符串错误；
      零拷贝：const 入参引用，错误串仅缺失时分配） }
    function RequireInvoke(const AName: string; out AInvoke: TToolInvoke;
      out AErr: string): Boolean;
    function RequireSpec(const AName: string; out ASpec: TToolSpec;
      out AErr: string): Boolean;
  end;

{ K122: 显式多实例隔离 }
function CreateToolRegistry: TToolRegistry;
function FreeToolRegistry(var AReg: TToolRegistry): Boolean;

{ 默认单例薄委托（私有化封装：实现区 strict private var，无单元 var 裸露；
  p1-registry-guard：全局仅 deprecated 转发不断行为，新代码走实例隔离
  CreateToolRegistry/RegisterCap/RequireInvoke/RequireSpec；nil 守卫见实现区） }
function RegistryRegisterCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
  deprecated 'use instance TToolRegistry.RegisterCap via CreateToolRegistry (global is deprecated forwarding)';
function RegistryFindInvoke(const AName: string): TToolInvoke;
  deprecated 'use instance TToolRegistry.RequireInvoke via CreateToolRegistry (global is deprecated forwarding)';
function RegistryFindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
  deprecated 'use instance TToolRegistry.RequireSpec via CreateToolRegistry (global is deprecated forwarding)';
function RegistryListNames: TStringArray;
  deprecated 'use instance TToolRegistry.ListNames via CreateToolRegistry (global is deprecated forwarding)';
function RegistryListSpecs: TToolSpecArray;
  deprecated 'use instance TToolRegistry.ListSpecs via CreateToolRegistry (global is deprecated forwarding)';
procedure RegistryClear;
  deprecated 'use instance TToolRegistry.Clear via CreateToolRegistry (global is deprecated forwarding)';
function GetDefaultRegistry: TToolRegistry;
  deprecated 'use CreateToolRegistry instance isolation (global default is deprecated forwarding)';
{ K6.1 三字段默认单例委托 }
function RegistrySetMeta(const AName, ATaxonomy, AVersion: string;
  APersisted: Boolean): Boolean;
  deprecated 'use instance TToolRegistry.SetMeta via CreateToolRegistry (global is deprecated forwarding)';
function RegistryGetMeta(const AName: string; out ATaxonomy, AVersion: string;
  out APersisted: Boolean): Boolean;
  deprecated 'use instance TToolRegistry.GetMeta via CreateToolRegistry (global is deprecated forwarding)';
{ p1-registry-guard：具名守卫（缺失返回带工具名与原因字符串错误；
  RequireRegistry 覆盖默认单例 nil；RequireTool* 覆盖显式实例 nil/缺失） }
function RequireRegistry(out AErr: string): TToolRegistry;
function RequireToolInvoke(AReg: TToolRegistry; const AName: string;
  out AInvoke: TToolInvoke; out AErr: string): Boolean;
function RequireToolSpec(AReg: TToolRegistry; const AName: string;
  out ASpec: TToolSpec; out AErr: string): Boolean;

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

constructor TToolRegistry.Create;
begin
  inherited Create;
  FMu := RecursiveMutex;
end;

destructor TToolRegistry.Destroy;
begin
  FMu := nil;
  inherited Destroy;
end;

function TToolRegistry.Count: Integer;
begin
  FMu.Acquire;
  try
    Result := Length(FItems);
  finally
    FMu.Release;
  end;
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
  FMu.Acquire;
  try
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
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.FindInvoke(const AName: string): TToolInvoke;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Name = AName then Exit(FItems[I].Invoke);
    Result := nil;
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.FindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Name = AName then
      begin
        ASpec := FItems[I].Spec;
        Exit(True);
      end;
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.ListNames: TStringArray;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    Result := nil;
    SetLength(Result, Length(FItems));
    for I := 0 to High(FItems) do Result[I] := FItems[I].Name;
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.ListSpecs: TToolSpecArray;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    Result := nil;
    SetLength(Result, Length(FItems));
    for I := 0 to High(FItems) do Result[I] := FItems[I].Spec;
  finally
    FMu.Release;
  end;
end;

procedure TToolRegistry.Clear;
begin
  FMu.Acquire;
  try
    SetLength(FItems, 0);
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.SetMeta(const AName, ATaxonomy, AVersion: string;
  APersisted: Boolean): Boolean;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Name = AName then
      begin
        FItems[I].Taxonomy := ATaxonomy;
        FItems[I].Version := AVersion;
        FItems[I].Persisted := APersisted;
        Exit(True);
      end;
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.GetMeta(const AName: string; out ATaxonomy,
  AVersion: string; out APersisted: Boolean): Boolean;
var
  I: Integer;
begin
  FMu.Acquire;
  try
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
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.RequireInvoke(const AName: string; out AInvoke: TToolInvoke;
  out AErr: string): Boolean;
begin
  AInvoke := nil;
  if AName = '' then
  begin
    AErr := 'invalid tool name: name is empty';
    Exit(False);
  end;
  FMu.Acquire;
  try
    AInvoke := FindInvoke(AName);
    if Assigned(AInvoke) then
    begin
      AErr := '';
      Exit(True);
    end;
    AErr := '[' + AName + '] unknown tool: not registered';
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.RequireSpec(const AName: string; out ASpec: TToolSpec;
  out AErr: string): Boolean;
begin
  if AName = '' then
  begin
    ASpec := Default(TToolSpec);
    AErr := 'invalid tool name: name is empty';
    Exit(False);
  end;
  FMu.Acquire;
  try
    if FindSpec(AName, ASpec) then
    begin
      AErr := '';
      Exit(True);
    end;
    ASpec := Default(TToolSpec);
    AErr := '[' + AName + '] unknown tool: not registered';
    Result := False;
  finally
    FMu.Release;
  end;
end;

function RegistryRegisterCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
begin
  { p1-registry-guard：全局委托 nil 守卫（final 后/未初始化不 AV） }
  if GDefault = nil then Exit(False);
  Result := GDefault.RegisterCap(AName, ADescription, AInputSchema, AClass, ASide, AInvoke, ACapabilities);
end;

function RegistryFindInvoke(const AName: string): TToolInvoke;
begin
  if GDefault = nil then
  begin
    Result := nil;
    Exit;
  end;
  Result := GDefault.FindInvoke(AName);
end;

function RegistryFindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
begin
  if GDefault = nil then
  begin
    ASpec := Default(TToolSpec);
    Exit(False);
  end;
  Result := GDefault.FindSpec(AName, ASpec);
end;

function RegistryListNames: TStringArray;
begin
  if GDefault = nil then
  begin
    Result := nil;
    Exit;
  end;
  Result := GDefault.ListNames;
end;

function RegistryListSpecs: TToolSpecArray;
begin
  if GDefault = nil then
  begin
    Result := nil;
    Exit;
  end;
  Result := GDefault.ListSpecs;
end;

procedure RegistryClear;
begin
  if GDefault = nil then Exit;
  GDefault.Clear;
end;

function GetDefaultRegistry: TToolRegistry;
begin
  Result := GDefault;
end;

function RegistrySetMeta(const AName, ATaxonomy, AVersion: string;
  APersisted: Boolean): Boolean;
begin
  if GDefault = nil then Exit(False);
  Result := GDefault.SetMeta(AName, ATaxonomy, AVersion, APersisted);
end;

function RegistryGetMeta(const AName: string; out ATaxonomy, AVersion: string;
  out APersisted: Boolean): Boolean;
begin
  if GDefault = nil then
  begin
    ATaxonomy := '';
    AVersion := '';
    APersisted := False;
    Exit(False);
  end;
  Result := GDefault.GetMeta(AName, ATaxonomy, AVersion, APersisted);
end;

function RequireRegistry(out AErr: string): TToolRegistry;
begin
  if GDefault = nil then
  begin
    AErr := 'tool registry unavailable: default registry is nil';
    Result := nil;
    Exit;
  end;
  AErr := '';
  Result := GDefault;
end;

function RequireToolInvoke(AReg: TToolRegistry; const AName: string;
  out AInvoke: TToolInvoke; out AErr: string): Boolean;
begin
  AInvoke := nil;
  if AReg = nil then
  begin
    if AName = '' then
      AErr := 'tool registry unavailable: registry is nil, name is empty'
    else
      AErr := '[' + AName + '] tool registry unavailable: registry is nil';
    Exit(False);
  end;
  Result := AReg.RequireInvoke(AName, AInvoke, AErr);
end;

function RequireToolSpec(AReg: TToolRegistry; const AName: string;
  out ASpec: TToolSpec; out AErr: string): Boolean;
begin
  if AReg = nil then
  begin
    ASpec := Default(TToolSpec);
    if AName = '' then
      AErr := 'tool registry unavailable: registry is nil, name is empty'
    else
      AErr := '[' + AName + '] tool registry unavailable: registry is nil';
    Exit(False);
  end;
  Result := AReg.RequireSpec(AName, ASpec, AErr);
end;

initialization
  GDefault := TToolRegistry.Create;

finalization
  GDefault.Free;
  GDefault := nil;

end.
