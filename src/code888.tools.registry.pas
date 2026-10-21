unit code888.tools.registry;

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.sync,
  code888.protocol.types,
  code888.protocol,
  code888.workspace.permission,
  code888.tools.base;

type
  TToolRegistry = class
  strict private
    FItems: array of TToolEntry;
    { T-24 装配去重：per-registry 代号认领（键/代由调用方定义，registry
      只存不解释）。全局缓存会让新 registry 误判已注册，故必须实例化。 }
    FClaimKeys: TStringArray;
    FClaimVals: array of Integer;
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
    { toolctx 窄注册入口（新代码优先；旧 TToolInvoke 经 converters 兼容调用；
      零拷贝 const 引用；同名覆盖并清对侧槽，meta 保留） }
    function RegisterExecInvoke(const AName, ADescription: string;
      const AInputSchema: TOwnedJson; AClass: TPermissionClass;
      ASide: TSideEffect; AInvoke: TExecToolInvoke;
      const ACapabilities: TToolCapabilities): Boolean;
    function RegisterNetInvoke(const AName, ADescription: string;
      const AInputSchema: TOwnedJson; AClass: TPermissionClass;
      ASide: TSideEffect; AInvoke: TNetToolInvoke;
      const ACapabilities: TToolCapabilities): Boolean;
    { 一轮兼容胖桥：仅填充旧签名槽，不碰窄槽/spec/meta；
      装配者在窄注册后为同名条目补胖桥，旧调用方经胖槽直达；
      缺席条目/nil 指针即 False；REMOVAL_IN next-round。 }
    function RegisterFatBridge(const AName: string;
      AInvoke: TToolInvoke): Boolean;
    function FindExecInvoke(const AName: string): TExecToolInvoke;
    function FindNetInvoke(const AName: string): TNetToolInvoke;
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
    function RequireExecInvoke(const AName: string; out AInvoke: TExecToolInvoke;
      out AErr: string): Boolean;
    function RequireNetInvoke(const AName: string; out AInvoke: TNetToolInvoke;
      out AErr: string): Boolean;
    function RequireSpec(const AName: string; out ASpec: TToolSpec;
      out AErr: string): Boolean;
    { D2-T4b：显式 lane 声明（未注册名/空名即 False；tlInherit=清除回落）。
      注册覆盖重建 Spec（RegisterExecInvoke 同名覆盖），声明须在全量
      注册完成后下达（装配尾部 DeclarePhase3Lanes 单源）。 }
    function SetToolLane(const AName: string; ALane: TToolLane): Boolean;
    { T-24 装配去重：同键同代返回 True（已认领，调用方跳过）；首见/新代
      登记并返回 False。键与代号语义归调用方（MCP 首批消费）。 }
    function ClaimGeneration(const AKey: string; AGen: Integer): Boolean;
  end;

{ K122: 显式多实例隔离 }
function CreateToolRegistry: TToolRegistry;
function FreeToolRegistry(var AReg: TToolRegistry): Boolean;

{ 默认单例薄委托（私有化封装：实现区 strict private var，无单元 var 裸露；
  p1-registry-guard：全局仅 deprecated 转发不断行为，新代码走实例隔离
  CreateToolRegistry/RegisterCap/RequireInvoke/RequireSpec；nil 守卫见实现区）。
  删除轮次：下一轮删除全局默认单例委托，全量走实例；REMOVAL_IN next-round。 }
function RegistryRegisterCap(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TToolInvoke;
  const ACapabilities: TToolCapabilities): Boolean;
  deprecated 'use instance TToolRegistry.RegisterCap via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
function RegistryFindInvoke(const AName: string): TToolInvoke;
  deprecated 'use instance TToolRegistry.RequireInvoke via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
function RegistryFindSpec(const AName: string; out ASpec: TToolSpec): Boolean;
  deprecated 'use instance TToolRegistry.RequireSpec via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
function RegistryListNames: TStringArray;
  deprecated 'use instance TToolRegistry.ListNames via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
function RegistryListSpecs: TToolSpecArray;
  deprecated 'use instance TToolRegistry.ListSpecs via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
procedure RegistryClear;
  deprecated 'use instance TToolRegistry.Clear via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
function GetDefaultRegistry: TToolRegistry;
  deprecated 'use CreateToolRegistry instance isolation (global default is deprecated forwarding; REMOVAL_IN next-round)';
{ K6.1 三字段默认单例委托 }
function RegistrySetMeta(const AName, ATaxonomy, AVersion: string;
  APersisted: Boolean): Boolean;
  deprecated 'use instance TToolRegistry.SetMeta via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
function RegistryGetMeta(const AName: string; out ATaxonomy, AVersion: string;
  out APersisted: Boolean): Boolean;
  deprecated 'use instance TToolRegistry.GetMeta via CreateToolRegistry (global is deprecated forwarding; REMOVAL_IN next-round)';
{ p1-registry-guard：具名守卫（缺失返回带工具名与原因字符串错误；
  RequireRegistry 覆盖默认单例 nil；RequireTool* 覆盖显式实例 nil/缺失） }
function RequireRegistry(out AErr: string): TToolRegistry;
function RequireToolInvoke(AReg: TToolRegistry; const AName: string;
  out AInvoke: TToolInvoke; out AErr: string): Boolean;
function RequireToolSpec(AReg: TToolRegistry; const AName: string;
  out ASpec: TToolSpec; out AErr: string): Boolean;
{ toolctx 窄守卫（显式实例 nil/缺失具名错误；旧槽工具须经 converters 桥接） }
function RequireToolExecInvoke(AReg: TToolRegistry; const AName: string;
  out AInvoke: TExecToolInvoke; out AErr: string): Boolean;
function RequireToolNetInvoke(AReg: TToolRegistry; const AName: string;
  out AInvoke: TNetToolInvoke; out AErr: string): Boolean;
{ P2-112 缺席文面单源（`tool registry unavailable: …` 在 RequireRegistry
  默认空守卫 + 四 Require* 显式空守卫（空名/具名双形）共九处手写，
  改词须九改；此处叶常量唯一文本环 + 纯函数，九腿同词消费，门测同词钉住）。 }
function RegistryUnavailableDefaultText: string; inline;
function RegistryUnavailableNilText(const AName: string): string; inline;
{ P2-113 实例侧缺席文面单源（`invalid tool name: name is empty` 四腿 +
  `[<name>] unknown tool: not registered` 四腿 + `[<name>] <kind> invoke
  not registered: use converters bridge` 双腿共十处手写，改词须十改；
  此处叶常量唯一文本环 + 纯函数，十腿同词消费，门测同词钉住）。 }
function ToolInvalidNameText: string; inline;
function ToolUnknownText(const AName: string): string; inline;
function ToolBridgeSlotText(const AName, AKind: string): string; inline;

implementation

uses
  nextpas.core.json.builder;

var
  { 刀 81 私有化：默认单例仅本单元实现区可见，非单元 var 裸露；
    free 函数薄委托到此，外部无法直接篡改跨会话污染 }
  GDefault: TToolRegistry = nil;

const
  { P2-112 缺席前缀叶常量唯一文本环（`tool registry unavailable: ` +
    默认空/显式空双形后缀；RequireRegistry 一腿 + 四 Require* 双形八腿
    同词消费，门测同词钉住）。 }
  kToolRegistryUnavailablePrefix = 'tool registry unavailable: ';
  kToolRegistryDefaultNilSuffix = 'default registry is nil';
  kToolRegistryNilEmptySuffix = 'registry is nil, name is empty';
  kToolRegistryNilSuffix = 'registry is nil';

  { P2-113 实例侧缺席叶常量唯一文本环（空名裸形 + `[<name>] unknown tool:
    not registered` 缺席形 + `[<name>] <kind> invoke not registered:
    use converters bridge` 窄槽桥接形；四 Require* 实例守卫十腿同词消费，
    门测同词钉住）。 }
  kToolInvalidNameText = 'invalid tool name: name is empty';
  kToolUnknownSuffix = 'unknown tool: not registered';
  kToolBridgeSlotSuffix = 'invoke not registered: use converters bridge';

{ P2-112 缺席文面纯函数（叶常量唯一文本环） }
function RegistryUnavailableDefaultText: string; inline;
begin
  Result := kToolRegistryUnavailablePrefix + kToolRegistryDefaultNilSuffix;
end;

{ P2-112 显式空守卫纯函数（叶常量唯一文本环：空名裸形/具名前缀双形） }
function RegistryUnavailableNilText(const AName: string): string; inline;
begin
  if AName = '' then
    Result := kToolRegistryUnavailablePrefix + kToolRegistryNilEmptySuffix
  else
    Result := '[' + AName + '] ' + kToolRegistryUnavailablePrefix +
      kToolRegistryNilSuffix;
end;

{ P2-113 实例侧缺席文面纯函数（叶常量唯一文本环） }
function ToolInvalidNameText: string; inline;
begin
  Result := kToolInvalidNameText;
end;

{ P2-113 实例缺席纯函数（叶常量唯一文本环：具名前缀 + 缺席后缀） }
function ToolUnknownText(const AName: string): string; inline;
begin
  Result := '[' + AName + '] ' + kToolUnknownSuffix;
end;

{ P2-113 窄槽桥接纯函数（叶常量唯一文本环：具名前缀 + 槽位 + 桥接后缀） }
function ToolBridgeSlotText(const AName, AKind: string): string; inline;
begin
  Result := '[' + AName + '] ' + AKind + ' ' + kToolBridgeSlotSuffix;
end;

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
        FItems[I].ExecInvoke := nil;
        FItems[I].NetInvoke := nil;
        Exit(True);
      end;
    SetLength(FItems, Length(FItems) + 1);
    FItems[High(FItems)].Name := AName;
    FItems[High(FItems)].Spec := Spec;
    FItems[High(FItems)].Invoke := AInvoke;
    FItems[High(FItems)].ExecInvoke := nil;
    FItems[High(FItems)].NetInvoke := nil;
    Result := True;
  finally
    FMu.Release;
  end;
end;

{ toolctx 窄注册：Exec 域（旧槽清 nil；同名覆盖 meta 保留；nil/空名/坏 spec 即 False） }
function TToolRegistry.RegisterExecInvoke(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TExecToolInvoke;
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
        FItems[I].Invoke := nil;
        FItems[I].ExecInvoke := AInvoke;
        FItems[I].NetInvoke := nil;
        Exit(True);
      end;
    SetLength(FItems, Length(FItems) + 1);
    FItems[High(FItems)].Name := AName;
    FItems[High(FItems)].Spec := Spec;
    FItems[High(FItems)].Invoke := nil;
    FItems[High(FItems)].ExecInvoke := AInvoke;
    FItems[High(FItems)].NetInvoke := nil;
    Result := True;
  finally
    FMu.Release;
  end;
end;

{ toolctx 窄注册：Net 域（旧槽清 nil；同名覆盖 meta 保留；nil/空名/坏 spec 即 False） }
function TToolRegistry.RegisterNetInvoke(const AName, ADescription: string;
  const AInputSchema: TOwnedJson; AClass: TPermissionClass;
  ASide: TSideEffect; AInvoke: TNetToolInvoke;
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
        FItems[I].Invoke := nil;
        FItems[I].ExecInvoke := nil;
        FItems[I].NetInvoke := AInvoke;
        Exit(True);
      end;
    SetLength(FItems, Length(FItems) + 1);
    FItems[High(FItems)].Name := AName;
    FItems[High(FItems)].Spec := Spec;
    FItems[High(FItems)].Invoke := nil;
    FItems[High(FItems)].ExecInvoke := nil;
    FItems[High(FItems)].NetInvoke := AInvoke;
    Result := True;
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.FindExecInvoke(const AName: string): TExecToolInvoke;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Name = AName then Exit(FItems[I].ExecInvoke);
    Result := nil;
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.FindNetInvoke(const AName: string): TNetToolInvoke;
var
  I: Integer;
begin
  FMu.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Name = AName then Exit(FItems[I].NetInvoke);
    Result := nil;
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
    SetLength(FClaimKeys, 0);
    SetLength(FClaimVals, 0);
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.ClaimGeneration(const AKey: string;
  AGen: Integer): Boolean;
var
  I: Integer;
begin
  Result := False;
  if AKey = '' then
    Exit;
  FMu.Acquire;
  try
    for I := 0 to High(FClaimKeys) do
      if FClaimKeys[I] = AKey then
      begin
        if FClaimVals[I] = AGen then
          Exit(True);
        FClaimVals[I] := AGen;
        Exit(False);
      end;
    SetLength(FClaimKeys, Length(FClaimKeys) + 1);
    SetLength(FClaimVals, Length(FClaimVals) + 1);
    FClaimKeys[High(FClaimKeys)] := AKey;
    FClaimVals[High(FClaimVals)] := AGen;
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

function TToolRegistry.SetToolLane(const AName: string;
  ALane: TToolLane): Boolean;
var
  I: Integer;
begin
  if AName = '' then
    Exit(False);
  FMu.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Name = AName then
      begin
        FItems[I].Spec.Lane := ALane;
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
    AErr := ToolInvalidNameText;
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
    AErr := ToolUnknownText(AName);
    Result := False;
  finally
    FMu.Release;
  end;
end;

{ toolctx 窄守卫：Exec 槽缺席即具名 False（旧槽工具经 converters 桥接，不直返） }
function TToolRegistry.RequireExecInvoke(const AName: string;
  out AInvoke: TExecToolInvoke; out AErr: string): Boolean;
var
  I: Integer;
begin
  AInvoke := nil;
  if AName = '' then
  begin
    AErr := ToolInvalidNameText;
    Exit(False);
  end;
  FMu.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Name = AName then
      begin
        if Assigned(FItems[I].ExecInvoke) then
        begin
          AInvoke := FItems[I].ExecInvoke;
          AErr := '';
          Exit(True);
        end;
        AErr := ToolBridgeSlotText(AName, 'exec');
        Exit(False);
      end;
    AErr := ToolUnknownText(AName);
    Result := False;
  finally
    FMu.Release;
  end;
end;

{ toolctx 窄守卫：Net 槽缺席即具名 False（旧槽工具经 converters 桥接，不直返） }
function TToolRegistry.RequireNetInvoke(const AName: string;
  out AInvoke: TNetToolInvoke; out AErr: string): Boolean;
var
  I: Integer;
begin
  AInvoke := nil;
  if AName = '' then
  begin
    AErr := ToolInvalidNameText;
    Exit(False);
  end;
  FMu.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Name = AName then
      begin
        if Assigned(FItems[I].NetInvoke) then
        begin
          AInvoke := FItems[I].NetInvoke;
          AErr := '';
          Exit(True);
        end;
        AErr := ToolBridgeSlotText(AName, 'net');
        Exit(False);
      end;
    AErr := ToolUnknownText(AName);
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
    AErr := ToolInvalidNameText;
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
    AErr := ToolUnknownText(AName);
    Result := False;
  finally
    FMu.Release;
  end;
end;

function TToolRegistry.RegisterFatBridge(const AName: string;
  AInvoke: TToolInvoke): Boolean;
var
  I: Integer;
begin
  if AName = '' then Exit(False);
  if not Assigned(AInvoke) then Exit(False);
  FMu.Acquire;
  try
    for I := 0 to High(FItems) do
      if FItems[I].Name = AName then
      begin
        FItems[I].Invoke := AInvoke;
        Exit(True);
      end;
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
    AErr := RegistryUnavailableDefaultText;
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
    AErr := RegistryUnavailableNilText(AName);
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
    AErr := RegistryUnavailableNilText(AName);
    Exit(False);
  end;
  Result := AReg.RequireSpec(AName, ASpec, AErr);
end;

function RequireToolExecInvoke(AReg: TToolRegistry; const AName: string;
  out AInvoke: TExecToolInvoke; out AErr: string): Boolean;
begin
  AInvoke := nil;
  if AReg = nil then
  begin
    AErr := RegistryUnavailableNilText(AName);
    Exit(False);
  end;
  Result := AReg.RequireExecInvoke(AName, AInvoke, AErr);
end;

function RequireToolNetInvoke(AReg: TToolRegistry; const AName: string;
  out AInvoke: TNetToolInvoke; out AErr: string): Boolean;
begin
  AInvoke := nil;
  if AReg = nil then
  begin
    AErr := RegistryUnavailableNilText(AName);
    Exit(False);
  end;
  Result := AReg.RequireNetInvoke(AName, AInvoke, AErr);
end;

initialization
  GDefault := TToolRegistry.Create;

finalization
  GDefault.Free;
  GDefault := nil;

end.
