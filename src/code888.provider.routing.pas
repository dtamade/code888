{**
 * provider.routing — 模型路由（Wave 3 刀 12）。
 *
 * variant 体系（具名 variant → provider + model + 尺寸档）+ 任务分流
 * （title/summary 走 small 便宜路径，其余走主路径；未配 small 回落主路）
 * + 本地模型目录表（openai_compat 泛接入点指本地 base URL；75+ 不自研，
 * 任意 OpenAI 兼容端点经 BaseURL + 模型名接入）。
 *
 * knife 9 `SetCompactionProvider` 槽的路由填充：`CompactionProvider` 即
 * `Resolve(mtSummary)`（装配侧 `Rt.SetCompactionProvider(Router.CompactionProvider)`，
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

type
  { 尺寸档：small=便宜（title/summary/本地小参），large=主推理 }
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

  TModelRouter = class
  private
    FMain: TLLMProvider;
    FSmall: TLLMProvider;
    FVariants: TModelVariantArray;
    FBound: array of TLLMProvider;
    FLocals: TLocalModelArray;
    function FindVariant(const AName: string): Integer;
    function FindLocal(const AName: string): Integer;
  public
    constructor Create(AMain: TLLMProvider);
    { 具名 variant + 实例绑定（拥有接口引用；同名覆盖） }
    procedure RegisterVariant(const V: TModelVariant;
      AProvider: TLLMProvider);
    { JSON 表 variant 绑定注册表现有实例（未知名 fail-closed） }
    function BindVariant(const V: TModelVariant; out Err: string): Boolean;
    function ResolveVariant(const AName: string;
      out AProvider: TLLMProvider): Boolean;
    { 便宜路径显式指定（优先于一切 variant） }
    procedure SetSmallProvider(AProvider: TLLMProvider);
    function HasSmallPath: Boolean;
    { 任务分流：title/summary→small（未配回落 main）；其余→main }
    function Resolve(ATask: TModelTask): TLLMProvider;
    { knife 9 槽填充：即 summary 路由 }
    function CompactionProvider: TLLMProvider;
    { 本地模型：compat 实例 + variant（small）+ 目录行，一次登记 }
    function AddLocalModel(const AName, ABaseURL, AModel: string;
      out Err: string): Boolean;
    function FindLocalModel(const AName: string;
      out ALocal: TLocalModel): Boolean;
    function LocalModelCount: Integer;
    function VariantCount: Integer;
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
  code888.provider.openai;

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

{ ── router ── }

constructor TModelRouter.Create(AMain: TLLMProvider);
begin
  inherited Create;
  FMain := AMain;
  FSmall := nil;
  SetLength(FVariants, 0);
  SetLength(FBound, 0);
  SetLength(FLocals, 0);
end;

function TModelRouter.FindVariant(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FVariants) do
    if FVariants[I].Name = AName then
      Exit(I);
  Result := -1;
end;

function TModelRouter.FindLocal(const AName: string): Integer;
var
  I: Integer;
begin
  for I := 0 to High(FLocals) do
    if FLocals[I].Name = AName then
      Exit(I);
  Result := -1;
end;

procedure TModelRouter.RegisterVariant(const V: TModelVariant;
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

function TModelRouter.ResolveVariant(const AName: string;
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

function TModelRouter.BindVariant(const V: TModelVariant;
  out Err: string): Boolean;
var
  P: TLLMProvider;
begin
  Result := False;
  Err := '';
  if not ProviderRegistered(V.ProviderName) then
  begin
    Err := 'routing: unknown provider ' + V.ProviderName;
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

procedure TModelRouter.SetSmallProvider(AProvider: TLLMProvider);
begin
  FSmall := AProvider;
end;

function TModelRouter.HasSmallPath: Boolean;
begin
  Result := FSmall <> nil;
end;

function TModelRouter.Resolve(ATask: TModelTask): TLLMProvider;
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

function TModelRouter.CompactionProvider: TLLMProvider;
begin
  Result := Resolve(mtSummary);
end;

function TModelRouter.AddLocalModel(const AName, ABaseURL, AModel: string;
  out Err: string): Boolean;
var
  V: TModelVariant;
  P: TLLMProvider;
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
  P := BuildCompatProvider(ABaseURL, AModel);
  SetLength(FLocals, Length(FLocals) + 1);
  FLocals[High(FLocals)].Name := AName;
  FLocals[High(FLocals)].BaseURL := ABaseURL;
  FLocals[High(FLocals)].Model := AModel;
  V.Name := AName;
  V.ProviderName := 'openai_compat';
  V.Model := AModel;
  V.Size := msSmall;
  RegisterVariant(V, P);
  Result := True;
end;

function TModelRouter.FindLocalModel(const AName: string;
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

function TModelRouter.LocalModelCount: Integer;
begin
  Result := Length(FLocals);
end;

function TModelRouter.VariantCount: Integer;
begin
  Result := Length(FVariants);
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
