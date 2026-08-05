unit code888.config;
{**
 * M9 config facade：TOML 配置加载 + 热重载。
 *
 * 契约：docs/config/CONTRACT.md · 架构：docs/config/ARCHITECTURE.md
 * 底座：nextpas.core.config（TOML 解析/Getter/ToJson）+ nextpas.core.config.watcher
 * 错误模型：EConfigError（ECore 子类）
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.config,
  nextpas.core.config.watcher;

type
  { core 底座配置对象（避免与 TConfig 同名遮蔽） }
  CoreTConfig = nextpas.core.config.TConfig;

  EConfigError = class(ECore);

  { 热重载回调：watcher 检测文件变化并成功重载后调用 }
  TConfigChangeEvent = procedure(ASender: TObject);

  TConfig = class
  private
    FCfg: CoreTConfig;
    FWatcher: TConfigWatcher;
    FLayers: array of string;
    FOnChange: TConfigChangeEvent;
    procedure HandleReload(ASender: CoreTConfig);
    procedure Rebuild;
    function TopLayer: string;
  public
    constructor Create(const APath: string);
    { M9 S2: 分层加载；≥1 层，后层覆盖前层；任一层失败 → EConfigError }
    constructor Create(const ALayers: array of string); overload;
    destructor Destroy; override;
    { 强类型读取；缺失 key 返回缺省值 }
    function GetStr(const AKey: string; const ADefault: string = ''): string;
    function GetInt(const AKey: string; ADefault: Int64 = 0): Int64;
    function GetBool(const AKey: string; ADefault: Boolean = False): Boolean;
    function GetStrArray(const AKey: string): TStringArray;
    { 通用 JSON 出口 }
    function ToJson: string;
    { 启动热重载监听；文件变化且重载成功 → 回调 }
    procedure Watch(const AOnChange: TConfigChangeEvent);
    { 手动轮询一次；检测到变化且重载成功 → True + 回调；坏 TOML → False + 保持旧配置 }
    function CheckReload: Boolean;
    property Path: string read TopLayer;
  end;

{ M9 S3: 自动发现——按序返回存在的候选文件；缺失静默跳过（纯函数） }
function DiscoverConfigLayers(const ACandidates: array of string): TStringArray;

implementation

uses
  nextpas.core.fs,
  nextpas.core.path;

function DiscoverConfigLayers(const ACandidates: array of string): TStringArray;
var
  I, N: Integer;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(ACandidates) do
  begin
    if ACandidates[I] = '' then
      Continue;
    if not Exists(ACandidates[I]) then
      Continue;
    SetLength(Result, N + 1);
    Result[N] := ACandidates[I];
    Inc(N);
  end;
end;

constructor TConfig.Create(const APath: string);
begin
  inherited Create;
  SetLength(FLayers, 1);
  FLayers[0] := APath;
  FCfg := nil;
  FWatcher := nil;
  FOnChange := nil;
  Rebuild;
end;

constructor TConfig.Create(const ALayers: array of string); overload;
var
  I: Integer;
begin
  inherited Create;
  if Length(ALayers) < 1 then
    raise EConfigError.Create('config layers: at least one layer required');
  SetLength(FLayers, Length(ALayers));
  for I := 0 to High(ALayers) do
    FLayers[I] := ALayers[I];
  FCfg := nil;
  FWatcher := nil;
  FOnChange := nil;
  Rebuild;
end;

procedure TConfig.Rebuild;
var
  I: Integer;
  Err: string;
  Tmp: CoreTConfig;
begin
  FCfg.Free;
  FCfg := CoreTConfig.Create;
  if not FCfg.TryLoadFromFile(FLayers[0], cfToml, Err) then
  begin
    FCfg.Free;
    FCfg := nil;
    raise EConfigError.Create('config load failed: ' + FLayers[0] + ': ' + Err);
  end;
  for I := 1 to High(FLayers) do
  begin
    Tmp := CoreTConfig.Create;
    try
      if not Tmp.TryLoadFromFile(FLayers[I], cfToml, Err) then
        raise EConfigError.Create('config load failed: ' + FLayers[I] + ': ' + Err);
      FCfg.MergeFrom(Tmp);
    finally
      Tmp.Free;
    end;
  end;
end;

function TConfig.TopLayer: string;
begin
  Result := FLayers[High(FLayers)];
end;

destructor TConfig.Destroy;
begin
  FWatcher.Free;
  FCfg.Free;
  inherited Destroy;
end;

procedure TConfig.HandleReload(ASender: CoreTConfig);
begin
  if Assigned(FOnChange) then
    FOnChange(Self);
end;

function TConfig.GetStr(const AKey: string; const ADefault: string): string;
begin
  Result := FCfg.GetString(AKey, ADefault);
end;

function TConfig.GetInt(const AKey: string; ADefault: Int64): Int64;
begin
  Result := FCfg.GetInt(AKey, ADefault);
end;

function TConfig.GetBool(const AKey: string; ADefault: Boolean): Boolean;
begin
  Result := FCfg.GetBool(AKey, ADefault);
end;

function TConfig.GetStrArray(const AKey: string): TStringArray;
begin
  Result := FCfg.GetStringArray(AKey);
end;

function TConfig.ToJson: string;
begin
  Result := FCfg.ToJson;
end;

procedure TConfig.Watch(const AOnChange: TConfigChangeEvent);
begin
  FOnChange := AOnChange;
  if FWatcher = nil then
  begin
    FWatcher := TConfigWatcher.Create(FCfg, TopLayer, cfToml);
    FWatcher.OnReload := @HandleReload;
  end;
end;

function TConfig.CheckReload: Boolean;
begin
  if FWatcher = nil then
    Exit(False);
  try
    Result := FWatcher.CheckReload;
    if Result then
      Rebuild;  { M9 S2: 重载后重建全层 merge，保留底层值 }
  except
    { 坏 TOML 重载：core 抛错；保持旧配置，不回调 }
    Result := False;
  end;
end;

end.
