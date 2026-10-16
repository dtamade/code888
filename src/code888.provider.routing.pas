{**
 * provider.routing — 模型路由（Wave 3 刀 12）。
 *
 * variant 体系（具名 variant → provider + model + 尺寸档）+ 任务分流
 * （title/summary 走 small 便宜路径，其余走主路径；未配 small 回落主路）
 * + 本地模型目录表（compat 泛接入点指本地 base URL；75+ 不自研，
 * 任意兼容端点经 BaseURL + 模型名接入）。
 *
 * knife 9 `SetCompactionProvider` 槽的路由填充：`CompactionProvider` 即
 * `Resolve(mtSummary)`（装配侧 `Rt.Assembly.SetCompactionProvider(Router.CompactionProvider)`，
 * CLI 装配属 Wave 4 surface，本刀给路由 + 门测钉组合语义）。
 * 纯内存表 + 接口持有；零网络（实例构造不拨号）。
 *
 * 对照 opencode models（借 variant 具名 + cheap/expensive 分流义；
 * 拒 75+ 自研目录与 cost 表——compat 泛接入替代）。
 * 禁止 uses FPC RTL；只 nextpas.core.* facade。
 *}

{$I nextpas.core.settings.inc}

unit code888.provider.routing;

interface

uses
  nextpas.core.base,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.protocol,
  code888.provider;

{ R823 路由未知 provider 拒收文面单源（variant 绑定 + 本地模型接入两腿
  手写前缀；改词须两改；叶常量唯一文本环，门测同词钉住）。 }
const
  kRoutingUnknownProviderPrefix = 'routing: unknown provider ';

type
  TModelSize = (msSmall, msLarge);
  { 任务种：title/summary 可走便宜路径；chat/plan-review 恒主路 }
  TModelTask = (mtChat, mtTitle, mtSummary, mtPlanReview);

  TModelVariant = record
    Name: string;
    ProviderName: string;
    Model: string;
    Size: TModelSize;
  end;
  TModelVariantArray = array of TModelVariant;

  TLocalModel = record
    Name: string;
    BaseURL: string;
    Model: string;
  end;
  TLocalModelArray = array of TLocalModel;

  { 口1 VariantRegistry：具名 variant → 实例绑定（拥有接口引用；同名覆盖；
    Bind 未知名 fail-closed；零字面量，纯注册表） }
  TModelVariantRegistry = class
  private
    FVariants: TModelVariantArray;
    FBound: array of TLLMProvider;
    function FindVariant(const AName: string): Integer;
  public
    procedure RegisterVariant(const V: TModelVariant;
      AProvider: TLLMProvider);
    function BindVariant(const V: TModelVariant; out Err: string): Boolean;
    function ResolveVariant(const AName: string;
      out AProvider: TLLMProvider): Boolean;
    function VariantCount: Integer;
  end;

  { 口2 LocalDirectory：本地模型目录行（name + base_url + model 纯记行；
    不建实例不绑 variant，零字面量；实例+variant 由调用方显式组装） }
  TLocalModelDirectory = class
  private
    FLocals: TLocalModelArray;
    function FindLocal(const AName: string): Integer;
  public
    function AddEntry(const AName, ABaseURL, AModel: string;
      out Err: string): Boolean;
    function FindLocalModel(const AName: string;
      out ALocal: TLocalModel): Boolean;
    function LocalModelCount: Integer;
  end;

  { 口3 TaskRoute：任务分流（title/summary→small，未配回落 main；
    chat/plan-review 恒主路；small 缺省 nil 由调用方显式传入） }
  TModelTaskRoute = class
  private
    FMain: TLLMProvider;
    FSmall: TLLMProvider;
  public
    constructor Create(AMain: TLLMProvider);
    procedure SetSmallProvider(AProvider: TLLMProvider);
    function HasSmallPath: Boolean;
    function Resolve(ATask: TModelTask): TLLMProvider;
    function CompactionProvider: TLLMProvider;
  end;

  { 薄组合门面（向后兼容；零拷贝委托三口，不另存表；新代码优先直用三口） }
  TModelRouter = class
  private
    FRegistry: TModelVariantRegistry;
    FDirectory: TLocalModelDirectory;
    FRoute: TModelTaskRoute;
  public
    constructor Create(AMain: TLLMProvider);
    destructor Destroy; override;
    { 口1 委托 }
    procedure RegisterVariant(const V: TModelVariant;
      AProvider: TLLMProvider);
    { JSON 表 variant 绑定注册表现有实例（未知名 fail-closed） }
    function BindVariant(const V: TModelVariant; out Err: string): Boolean;
    function ResolveVariant(const AName: string;
      out AProvider: TLLMProvider): Boolean;
    function VariantCount: Integer;
    { 口3 委托（便宜路径显式指定，优先于一切 variant） }
    procedure SetSmallProvider(AProvider: TLLMProvider);
    function HasSmallPath: Boolean;
    { 任务分流：title/summary→small（未配回落 main）；其余→main }
    function Resolve(ATask: TModelTask): TLLMProvider;
    { knife 9 槽填充：即 summary 路由 }
    function CompactionProvider: TLLMProvider;
    { 口2 显式口：本地模型一次登记（compat 实例 + variant + 目录行；
      provider 名与尺寸档由调用方显式传入，本单元零字面量缺省） }
    function AddLocalModel(const AName, ABaseURL, AModel,
      AProviderName: string; ASize: TModelSize;
      out Err: string): Boolean; overload;
    { 缺省口（deprecated 一轮：转发显式口，缺省取自 assemble 单源；
      新代码一律用显式口 + assemble 缺省常量） }
    function AddLocalModel(const AName, ABaseURL, AModel: string;
      out Err: string): Boolean; overload; deprecated
      'use explicit AddLocalModel with caller-supplied provider+size (assemble defaults)';
    function FindLocalModel(const AName: string;
      out ALocal: TLocalModel): Boolean;
    function LocalModelCount: Integer;
    { 三口直达（零拷贝返回持有实例，不转移所有权） }
    function VariantRegistry: TModelVariantRegistry;
    function LocalDirectory: TLocalModelDirectory;
    function TaskRoute: TModelTaskRoute;
  end;

{ 泛接入点：任意 OpenAI 兼容端点（75+ 不自研；本地模型同源） }
function BuildCompatProvider(const ABaseURL, AModel: string): TLLMProvider;
{ 单签名复用：任务分流后经 ProviderChatCompletion 三参主路（const 零拷贝；
  nil 路由/空分流抛 EInvalidArgument；重试/注册仍归 provider 单源，本单元不重算） }
function RouterChatCompletion(const ARouter: TModelRouter;
  ATask: TModelTask; const Messages: array of TMessage;
  const Tools: array of TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;

{ variant 表 JSON（provider 内自校验；实例绑定另行） }
function TryParseModelVariants(const AJson: string;
  out AVariants: TModelVariantArray; out Err: string): Boolean;
function ModelVariantsToJson(const AVariants: array of TModelVariant): string;
function ModelSizeFromStr(const S: string; out ASize: TModelSize): Boolean;
function ModelSizeToStr(ASize: TModelSize): string;
function ModelTaskToStr(ATask: TModelTask): string;

implementation

uses
  nextpas.core.exception,
  nextpas.core.json.builder,
  nextpas.core.text.conv,
  code888.provider.openai,
  code888.provider.assemble;

function ModelSizeFromStr(const S: string; out ASize: TModelSize): Boolean;
begin
  if S = 'small' then
  begin
    ASize := msSmall;
    Exit(True);
  end;
  if S = 'large' then
  begin
    ASize := msLarge;
    Exit(True);
  end;
  Result := False;
end;

function ModelSizeToStr(ASize: TModelSize): string;
begin
  if ASize = msSmall then
    Result := 'small'
  else
    Result := 'large';
end;

function ModelTaskToStr(ATask: TModelTask): string;
begin
  case ATask of
    mtChat: Result := 'chat';
    mtTitle: Result := 'title';
    mtSummary: Result := 'summary';
    mtPlanReview: Result := 'plan-review';
  end;
end;

function BuildCompatProvider(const ABaseURL, AModel: string): TLLMProvider;
var
  P: TOpenAICompatProvider;
begin
  P := TOpenAICompatProvider.Create(AModel);
  if ABaseURL <> '' then
    P.SetBaseURL(ABaseURL);
  Result := P;
end;

function ViewStr(const V: TJsonValue): string;
begin
  Result := V.AsStr.ToString;
end;

function TryParseModelVariants(const AJson: string;
  out AVariants: TModelVariantArray; out Err: string): Boolean;
var
  Doc: IJsonDocument;
  R, Arr, Item: TJsonValue;
  N, K: UInt32;
  V: TModelVariant;
  Sz: TModelSize;
begin
  Result := False;
  SetLength(AVariants, 0);
  Err := '';
  Doc := JsonParse(AJson);
  if Doc.HasError then
  begin
    Err := 'routing: bad variants json';
    Exit;
  end;
  R := Doc.Root;
  if not R.IsObject or not R.ObjectHas('variants') then
  begin
    Err := 'routing: missing variants array';
    Exit;
  end;
  Arr := R.ObjectGet('variants');
  if not Arr.IsArray then
  begin
    Err := 'routing: variants not array';
    Exit;
  end;
  N := Arr.ArrayLen;
  for K := 1 to N do
  begin
    Item := Arr.ArrayGet(K - 1);
    if not Item.IsObject then
    begin
      Err := 'routing: variant not object';
      Exit;
    end;
    if not Item.ObjectHas('name') or not Item.ObjectHas('provider') or
      not Item.ObjectHas('model') then
    begin
      Err := 'routing: variant needs name+provider+model';
      Exit;
    end;
    V.Name := ViewStr(Item.ObjectGet('name'));
    V.ProviderName := ViewStr(Item.ObjectGet('provider'));
    V.Model := ViewStr(Item.ObjectGet('model'));
    V.Size := msLarge;
    if Item.ObjectHas('size') then
    begin
      if not ModelSizeFromStr(ViewStr(Item.ObjectGet('size')), Sz) then
      begin
        Err := 'routing: bad size (small|large)';
        Exit;
      end;
      V.Size := Sz;
    end;
    if (V.Name = '') or (V.ProviderName = '') or (V.Model = '') then
    begin
      Err := 'routing: empty variant field';
      Exit;
    end;
    SetLength(AVariants, Length(AVariants) + 1);
    AVariants[High(AVariants)] := V;
  end;
  Result := True;
end;

function ModelVariantsToJson(const AVariants: array of TModelVariant): string;
var
  B: IJsonBuilder;
  I: Integer;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('variants');
  B.BeginArray;
  for I := 0 to High(AVariants) do
  begin
    B.BeginObject;
    B.Key('name'); B.Str(AVariants[I].Name);
    B.Key('provider'); B.Str(AVariants[I].ProviderName);
    B.Key('model'); B.Str(AVariants[I].Model);
    B.Key('size'); B.Str(ModelSizeToStr(AVariants[I].Size));
    B.EndObject;
  end;
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

{ ── 口1 VariantRegistry ── }

function TModelVariantRegistry.FindVariant(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FVariants) do
    if FVariants[I].Name = AName then
      Exit(I);
  Result := -1;
end;

procedure TModelVariantRegistry.RegisterVariant(const V: TModelVariant;
  AProvider: TLLMProvider);
var
  I: Integer;
begin
  I := FindVariant(V.Name);
  if I >= 0 then
  begin
    FVariants[I] := V;
    FBound[I] := AProvider;
    Exit;
  end;
  SetLength(FVariants, Length(FVariants) + 1);
  FVariants[High(FVariants)] := V;
  SetLength(FBound, Length(FBound) + 1);
  FBound[High(FBound)] := AProvider;
end;

function TModelVariantRegistry.ResolveVariant(const AName: string;
  out AProvider: TLLMProvider): Boolean;
var
  I: Integer;
begin
  Result := False;
  AProvider := nil;
  I := FindVariant(AName);
  if (I < 0) or (FBound[I] = nil) then
    Exit;
  AProvider := FBound[I];
  Result := True;
end;

function TModelVariantRegistry.BindVariant(const V: TModelVariant;
  out Err: string): Boolean;
var
  P: TLLMProvider;
begin
  Result := False;
  Err := '';
  if not ProviderRegistered(V.ProviderName) then
  begin
    Err := kRoutingUnknownProviderPrefix + V.ProviderName;
    Exit;
  end;
  try
    P := ResolveProvider(V.ProviderName);
  except
    on E: Exception do
    begin
      Err := 'routing: resolve failed: ' + E.Message;
      Exit;
    end;
  end;
  RegisterVariant(V, P);
  Result := True;
end;

function TModelVariantRegistry.VariantCount: Integer;
begin
  Result := Length(FVariants);
end;

{ ── 口2 LocalDirectory（纯记行；无实例构造） ── }

function TLocalModelDirectory.FindLocal(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FLocals) do
    if FLocals[I].Name = AName then
      Exit(I);
  Result := -1;
end;

function TLocalModelDirectory.AddEntry(const AName, ABaseURL, AModel: string;
  out Err: string): Boolean;
begin
  Result := False;
  Err := '';
  if (AName = '') or (ABaseURL = '') or (AModel = '') then
  begin
    Err := 'routing: local model needs name+base_url+model';
    Exit;
  end;
  if FindLocal(AName) >= 0 then
  begin
    Err := 'routing: duplicate local model';
    Exit;
  end;
  SetLength(FLocals, Length(FLocals) + 1);
  FLocals[High(FLocals)].Name := AName;
  FLocals[High(FLocals)].BaseURL := ABaseURL;
  FLocals[High(FLocals)].Model := AModel;
  Result := True;
end;

function TLocalModelDirectory.FindLocalModel(const AName: string;
  out ALocal: TLocalModel): Boolean;
var
  I: Integer;
begin
  Result := False;
  ALocal.Name := '';
  ALocal.BaseURL := '';
  ALocal.Model := '';
  I := FindLocal(AName);
  if I < 0 then
    Exit;
  ALocal := FLocals[I];
  Result := True;
end;

function TLocalModelDirectory.LocalModelCount: Integer;
begin
  Result := Length(FLocals);
end;

{ ── 口3 TaskRoute（纯分流；small 由调用方显式传入） ── }

constructor TModelTaskRoute.Create(AMain: TLLMProvider);
begin
  inherited Create;
  FMain := AMain;
  FSmall := nil;
end;

procedure TModelTaskRoute.SetSmallProvider(AProvider: TLLMProvider);
begin
  FSmall := AProvider;
end;

function TModelTaskRoute.HasSmallPath: Boolean;
begin
  Result := FSmall <> nil;
end;

function TModelTaskRoute.Resolve(ATask: TModelTask): TLLMProvider;
begin
  case ATask of
    mtTitle, mtSummary:
      if FSmall <> nil then
        Exit(FSmall);
  else
    { mtChat/mtPlanReview 恒主路 }
  end;
  Result := FMain;
end;

function TModelTaskRoute.CompactionProvider: TLLMProvider;
begin
  Result := Resolve(mtSummary);
end;

{ ── 薄组合门面（零拷贝委托；不另存表） ── }

constructor TModelRouter.Create(AMain: TLLMProvider);
begin
  inherited Create;
  FRegistry := TModelVariantRegistry.Create;
  try
    FDirectory := TLocalModelDirectory.Create;
    try
      FRoute := TModelTaskRoute.Create(AMain);
    except
      FDirectory.Free;
      raise;
    end;
  except
    FRegistry.Free;
    raise;
  end;
end;

destructor TModelRouter.Destroy;
begin
  FRoute.Free;
  FDirectory.Free;
  FRegistry.Free;
  inherited Destroy;
end;

procedure TModelRouter.RegisterVariant(const V: TModelVariant;
  AProvider: TLLMProvider);
begin
  FRegistry.RegisterVariant(V, AProvider);
end;

function TModelRouter.ResolveVariant(const AName: string;
  out AProvider: TLLMProvider): Boolean;
begin
  Result := FRegistry.ResolveVariant(AName, AProvider);
end;

function TModelRouter.BindVariant(const V: TModelVariant;
  out Err: string): Boolean;
begin
  Result := FRegistry.BindVariant(V, Err);
end;

function TModelRouter.VariantCount: Integer;
begin
  Result := FRegistry.VariantCount;
end;

procedure TModelRouter.SetSmallProvider(AProvider: TLLMProvider);
begin
  FRoute.SetSmallProvider(AProvider);
end;

function TModelRouter.HasSmallPath: Boolean;
begin
  Result := FRoute.HasSmallPath;
end;

function TModelRouter.Resolve(ATask: TModelTask): TLLMProvider;
begin
  Result := FRoute.Resolve(ATask);
end;

function TModelRouter.CompactionProvider: TLLMProvider;
begin
  Result := FRoute.CompactionProvider;
end;

function TModelRouter.AddLocalModel(const AName, ABaseURL, AModel,
  AProviderName: string; ASize: TModelSize;
  out Err: string): Boolean;
var
  V: TModelVariant;
  P: TLLMProvider;
begin
  Result := False;
  Err := '';
  if (AProviderName = '') then
  begin
    Err := 'routing: local model needs provider name';
    Exit;
  end;
  if not ProviderRegistered(AProviderName) then
  begin
    Err := kRoutingUnknownProviderPrefix + AProviderName;
    Exit;
  end;
  if not FDirectory.AddEntry(AName, ABaseURL, AModel, Err) then
    Exit;
  P := BuildCompatProvider(ABaseURL, AModel);
  V.Name := AName;
  V.ProviderName := AProviderName;
  V.Model := AModel;
  V.Size := ASize;
  FRegistry.RegisterVariant(V, P);
  Result := True;
end;

function TModelRouter.AddLocalModel(const AName, ABaseURL, AModel: string;
  out Err: string): Boolean;
var
  Sz: TModelSize;
begin
  { 缺省来自 assemble 单源（本单元零字面量）；转换失败 fail-closed }
  if not ModelSizeFromStr(DefaultRoutingLocalSizeName, Sz) then
  begin
    Err := 'routing: bad assemble default size';
    Exit(False);
  end;
  { 缺省 provider 幂等补齐（存量三参调用免手动注册；显式口仍严格 fail-closed） }
  if not ProviderRegistered(DefaultRoutingLocalProviderName) then
    EnsureOpenAICompatRegistered;
  Result := AddLocalModel(AName, ABaseURL, AModel,
    DefaultRoutingLocalProviderName, Sz, Err);
end;

function TModelRouter.FindLocalModel(const AName: string;
  out ALocal: TLocalModel): Boolean;
begin
  Result := FDirectory.FindLocalModel(AName, ALocal);
end;

function TModelRouter.LocalModelCount: Integer;
begin
  Result := FDirectory.LocalModelCount;
end;

function TModelRouter.VariantRegistry: TModelVariantRegistry;
begin
  Result := FRegistry;
end;

function TModelRouter.LocalDirectory: TLocalModelDirectory;
begin
  Result := FDirectory;
end;

function TModelRouter.TaskRoute: TModelTaskRoute;
begin
  Result := FRoute;
end;

function RouterChatCompletion(const ARouter: TModelRouter;
  ATask: TModelTask; const Messages: array of TMessage;
  const Tools: array of TToolSpec;
  const Options: TCompletionOptions): ILLMCompletion;
var
  P: TLLMProvider;
begin
  if ARouter = nil then
    raise EInvalidArgument.Create('RouterChatCompletion: nil router rejected');
  P := ARouter.Resolve(ATask);
  if P = nil then
    raise EInvalidArgument.Create('RouterChatCompletion: empty route for task');
  Result := ProviderChatCompletion(P, Messages, Tools, Options);
end;

end.
