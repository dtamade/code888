unit code888.config;
{**
 * M9 config facade：TOML 配置加载 + 热重载 + env overlay + 来源溯源。
 *
 * 契约：docs/config/CONTRACT.md · 架构：docs/config/ARCHITECTURE.md
 * 底座：nextpas.core.config（TOML 解析/Getter/ToJson）+ nextpas.core.config.watcher
 * 错误模型：EConfigError（ECore 子类）
 * M9 S5：层链最顶层 env overlay（CODE888_ + `__` 映射，core LoadFromEnv）
 * M9 S6：GetOrigin(key) 来源层查询 + Origins 层清单（审计/冲突排查）
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.config,
  nextpas.core.config.watcher,
  nextpas.core.regex,
  nextpas.core.text.conv;

type
  { core 底座配置对象（避免与 TConfig 同名遮蔽） }
  CoreTConfig = nextpas.core.config.TConfig;

  EConfigError = class(ECore);

  { 热重载回调：watcher 检测文件变化并成功重载后调用 }
  TConfigChangeEvent = procedure(ASender: TObject);

  { M9 S4: 值类型 + 约束声明 }
  TConfigValueKind = (cvStr, cvInt, cvBool, cvFloat, cvStrArray);

  TConfigRule = record
    Key: string;             { 点路径 }
    Kind: TConfigValueKind;
    Required: Boolean;       { 必填（缺失报错）；默认 False }
    Min: Int64;              { cvInt/cvFloat：数值下限（含端） }
    Max: Int64;              { cvInt/cvFloat：数值上限（含端） }
    Enum: array of string;   { cvStr：合法枚举集（空=不限） }
    Pattern: string;         { cvStr：正则（空=不限） }
  end;

  TConfigSchema = array of TConfigRule;

  TConfig = class
  private
    FCfg: CoreTConfig;
    FWatcher: TConfigWatcher;
    FLayers: array of string;
    { M9 S5:env overlay(CODE888_)映射 key 集——core LoadFromEnv 返回值,
      GetOrigin 'env' 判定用;层链最顶层,覆盖一切文件值 }
    FEnvKeys: TStringArray;
    { M9 S6:各文件层独立实例(GetOrigin 层来源查找/层指纹;与 FCfg 同源同序) }
    FFileLayerCfg: array of CoreTConfig;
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
    function GetFloat(const AKey: string; ADefault: Double = 0.0): Double;
    function GetStrArray(const AKey: string): TStringArray;
    { 通用 JSON 出口 }
    function ToJson: string;
    { 启动热重载监听；文件变化且重载成功 → 回调 }
    procedure Watch(const AOnChange: TConfigChangeEvent);
    { 手动轮询一次；检测到变化且重载成功 → True + 回调；坏 TOML → False + 保持旧配置 }
    function CheckReload: Boolean;
    { M9 S4: 值校验——逐条跑 schema，返回错误数组（`<key>: <reason>`，空=通过）。
      AStrict → schema 外的未知键也报错。缺失非必填不报错（缺省语义保持）。 }
    function Validate(const ASchema: TConfigSchema; AStrict: Boolean = False): TStringArray;
    { M9 S6: key 当前生效来源层——'env' / 层文件路径 / 'default'（冲突检测与审计） }
    function GetOrigin(const AKey: string): string;
    { 来源层清单（生效优先级序：'env' 最前，其后文件层按覆盖序） }
    function Origins: TStringArray;
    property Path: string read TopLayer;
  end;

{ M9 S4: 构造一条规则（Min/Max=0 且 Kind 非数值则跳过范围） }
function SchemaRule(const AKey: string; AKind: TConfigValueKind): TConfigRule;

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
  LPath: string;
begin
  { 各文件层独立实例先释放重建：GetOrigin 层来源查找复用（同源同序）；
    注意：构造器中途 raise 时 RTL 会自动调 Destroy 兜底清场，失败层不在此
    手动释放（避免二次 Free）。 }
  for I := 0 to High(FFileLayerCfg) do
    FFileLayerCfg[I].Free;
  SetLength(FFileLayerCfg, Length(FLayers));
  FCfg.Free;
  FCfg := CoreTConfig.Create;
  for I := 0 to High(FLayers) do
  begin
    FFileLayerCfg[I] := CoreTConfig.Create;
    if not FFileLayerCfg[I].TryLoadFromFile(FLayers[I], cfToml, Err) then
    begin
      LPath := FLayers[I];
      FCfg.Free;
      FCfg := nil;
      raise EConfigError.Create('config load failed: ' + LPath + ': ' + Err);
    end;
    FCfg.MergeFrom(FFileLayerCfg[I]);
  end;
  { M9 S5: env overlay 层——core LoadFromEnv 注入（CODE888_ 前缀 + `__`
    分段映射），位于层链最顶层、覆盖一切文件值；返回值 = env 层映射 key 集
    （GetOrigin 'env' 判定与热重载后刷新来源） }
  FEnvKeys := FCfg.LoadFromEnv('CODE888_');
end;

function TConfig.TopLayer: string;
begin
  Result := FLayers[High(FLayers)];
end;

{ M9 S6：来源层判定——env 最顶（FEnvKeys 为 core LoadFromEnv 映射集，
  key 已归一为小写点路径）；文件层从最高层倒序（后层覆盖前层，与
  MergeFrom 语义一致）；均无 → 'default'。AKey 大小写不敏感（与 core Has 一致）。 }
function TConfig.GetOrigin(const AKey: string): string;
var
  I: Integer;
  LKey: string;
begin
  LKey := LowerCase(AKey);
  for I := 0 to High(FEnvKeys) do
    if FEnvKeys[I] = LKey then
      Exit('env');
  for I := High(FLayers) downto 0 do
    if FFileLayerCfg[I].Has(LKey) then
      Exit(FLayers[I]);
  Result := 'default';
end;

{ 来源层清单（生效优先级序：'env' 最前，其后文件层按覆盖序）。
  层标签即稳定指纹（路径/env，不触发 IO 追溯——契约 #9）。 }
function TConfig.Origins: TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(FLayers) + 1);
  Result[0] := 'env';
  for I := 0 to High(FLayers) do
    Result[I + 1] := FLayers[I];
end;

destructor TConfig.Destroy;
var
  I: Integer;
begin
  FWatcher.Free;
  for I := 0 to High(FFileLayerCfg) do
    FFileLayerCfg[I].Free;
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

function TConfig.GetFloat(const AKey: string; ADefault: Double): Double;
begin
  Result := FCfg.GetFloat(AKey, ADefault);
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

function SchemaRule(const AKey: string; AKind: TConfigValueKind): TConfigRule;
begin
  Result.Key := AKey;
  Result.Kind := AKind;
  Result.Required := False;
  Result.Min := 0;
  Result.Max := 0;
  SetLength(Result.Enum, 0);
  Result.Pattern := '';
end;

function TConfig.Validate(const ASchema: TConfigSchema; AStrict: Boolean): TStringArray;
var
  I, J, N: Integer;
  V: Int64;
  F: Double;
  B: Boolean;
  Keys: TStringArray;
  Known: Boolean;
  Line: string;
begin
  Result := nil;
  N := 0;
  for I := 0 to High(ASchema) do
  begin
    { 缺失：Required 报错，否则跳过（缺省语义） }
    if not FCfg.Has(ASchema[I].Key) then
    begin
      if ASchema[I].Required then
      begin
        SetLength(Result, N + 1);
        Result[N] := ASchema[I].Key + ': missing required';
        Inc(N);
      end;
      Continue;
    end;
    { 类型校验 }
    case ASchema[I].Kind of
      cvInt:
        begin
          if not FCfg.TryGetInt(ASchema[I].Key, V) then
          begin
            SetLength(Result, N + 1);
            Result[N] := ASchema[I].Key + ': expected int';
            Inc(N);
            Continue;
          end;
          if ((ASchema[I].Min <> 0) or (ASchema[I].Max <> 0)) and
             ((V < ASchema[I].Min) or (V > ASchema[I].Max)) then
          begin
            Line := ASchema[I].Key + ': out of range [' +
              IntToStr(ASchema[I].Min) + ',' + IntToStr(ASchema[I].Max) + ']';
            SetLength(Result, N + 1);
            Result[N] := Line;
            Inc(N);
          end;
        end;
      cvFloat:
        begin
          if not FCfg.TryGetFloat(ASchema[I].Key, F) then
          begin
            SetLength(Result, N + 1);
            Result[N] := ASchema[I].Key + ': expected number';
            Inc(N);
            Continue;
          end;
          if ((ASchema[I].Min <> 0) or (ASchema[I].Max <> 0)) and
             ((F < ASchema[I].Min) or (F > ASchema[I].Max)) then
          begin
            SetLength(Result, N + 1);
            Result[N] := ASchema[I].Key + ': out of range [' +
              IntToStr(ASchema[I].Min) + ',' + IntToStr(ASchema[I].Max) + ']';
            Inc(N);
          end;
        end;
      cvBool:
        if not FCfg.TryGetBool(ASchema[I].Key, B) then
        begin
          SetLength(Result, N + 1);
          Result[N] := ASchema[I].Key + ': expected bool';
          Inc(N);
        end;
      cvStr:
        begin
          { 枚举 / 正则用原始字符串值 }
          if Length(ASchema[I].Enum) > 0 then
          begin
            J := 0;
            while (J <= High(ASchema[I].Enum)) and
                  (FCfg.GetString(ASchema[I].Key, '') <> ASchema[I].Enum[J]) do
              Inc(J);
            if J > High(ASchema[I].Enum) then
            begin
              Line := ASchema[I].Key + ': invalid value (expected one of: ';
              for J := 0 to High(ASchema[I].Enum) do
              begin
                if J > 0 then
                  Line := Line + ',';
                Line := Line + ASchema[I].Enum[J];
              end;
              Line := Line + ')';
              SetLength(Result, N + 1);
              Result[N] := Line;
              Inc(N);
            end;
          end;
          if ASchema[I].Pattern <> '' then
          begin
            try
              if not RegexIsMatch(ASchema[I].Pattern, FCfg.GetString(ASchema[I].Key, '')) then
              begin
                SetLength(Result, N + 1);
                Result[N] := ASchema[I].Key + ': does not match pattern';
                Inc(N);
              end;
            except
              { 坏正则：core 抛错 → 记一次并跳过 }
              SetLength(Result, N + 1);
              Result[N] := ASchema[I].Key + ': invalid pattern';
              Inc(N);
            end;
          end;
        end;
      cvStrArray:
        { 数组值不校验元素类型（GetStrArray 已处理） }
        ;
    end;
  end;
  { 严格模式：schema 外的未知键 }
  if AStrict then
  begin
    Keys := FCfg.GetKeys;
    for I := 0 to High(Keys) do
    begin
      Known := False;
      for J := 0 to High(ASchema) do
        if ASchema[J].Key = Keys[I] then
        begin
          Known := True;
          Break;
        end;
      if not Known then
      begin
        SetLength(Result, N + 1);
        Result[N] := Keys[I] + ': unknown key';
        Inc(N);
      end;
    end;
  end;
end;

end.
