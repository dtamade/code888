unit code888.provider.model;

{**
 * T-23 模型/推理强度选择单源（纯逻辑；零 IO、零注册表）。
 *
 * 职责（所有入口共用同一套判定，禁止各写一份）：
 * - provider 族规范名：`CanonicalProviderName` 的判定表下沉到本单元，
 *   assemble 只做薄委托（单源，不再两处各写）。
 * - 模型名 → 族推断：前缀表显式（claude/gpt/o1/o3/o4/gemini/grok/fake/replay），
 *   未知前缀 = 自定义/本地模型，原样透传（永不因目录表陈旧拒掉新模型）。
 * - `family:model` 限定式：显式跨家系选择；族名用规范名或别名。
 * - 裸名规则：沿当前有效 provider 族；若裸名前缀可判定为**另一族**，
 *   fail-fast 并给出可用清单（同 grok 的 "model belongs to provider X" 语义）。
 * - effort 值域：`low|medium|high`（''=不上送）；与配置键同值域。
 * - `/model` 清单：当前模型 + 族缺省模型（去重，稳定序）。
 *
 * 三仓对照（2026-10-20 实读）：
 * - codex：`--model` 接受任意串，模型目录只用于展示；跨 provider 由 profile 决定。
 * - opencode：`provider/model` 限定式，provider 与 model 同选；未知 provider 即错。
 * - grok-build：`/model` 列表 + 会话内切换，裸名沿当前路由。
 * 本仓取舍：限定式显式、裸名沿当前族、未知裸名透传（自定义模型永远可用），
 * 可判定的跨族裸名 fail-fast——把"静默打错模型"变成一次明确错误。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.strings,
  code888.version;

const
  CModelEffortLow = 'low';
  CModelEffortMedium = 'medium';
  CModelEffortHigh = 'high';

type
  TModelEffortLevels = array of string;

{ provider 规范名（与旧 `CanonicalProviderName` 逐值等价）：
  anthropic_messages|claude → anthropic；openai → openai_compat；
  xai → grok；其余小写直通。 }
function CanonicalProviderFamily(const AName: string): string;

{ 路由族（模型归属判定用）：openai_compat/openai_responses 归并为 openai；
  其余同规范名。 }
function ProviderModelFamily(const AName: string): string;

{ 模型名前缀 → 路由族规范名；'' = 未知（自定义/本地模型）。 }
function ModelFamilyOf(const AModel: string): string;

{ `family:model` / `family/model` 限定式：族名可判定且余部非空才算限定；
  否则 False（裸名）。输出族为规范名。两种分隔符都接受（opencode 用 `/`，
  但模型名本身可能含 `/`，故 `:` 优先按最早分隔符判定；未知族前缀原样保留）。 }
function SplitFamilyQualifiedModel(const ASpec: string;
  out AFamily, AModel: string): Boolean;

{ effort 归一（Trim+小写）与值域校验（'' 合法 = 不上送）。 }
function NormalizeEffort(const AEffort: string): string;
function ValidateEffort(const AEffort: string; out AErr: string): Boolean;

{ 模型选择校验（在已解析 provider 之后调用）：
  - 限定式族 ≠ 当前族 → 错（提示改 --provider 或限定式选对族）
  - 裸名可判定为另一族 → 错（提示可用清单）
  - 通过时 AModel = 去掉限定前缀后的线上模型名（裸名原样）
  AProviderFamily 接受任意别名（内部先规范）。 }
function ValidateModelForProvider(const AProviderFamily, ASpec: string;
  out AModel, AErr: string): Boolean;

{ 族缺省模型（与装配层同一常量；未知族 ''）。 }
function FamilyDefaultModel(const AProviderFamily: string): string;

{ `/model` 清单：当前模型（非空且未重复）+ 族缺省；稳定序。 }
function ModelChoices(const AProviderFamily, ACurrentModel: string): TStringArray;

{ 状态栏/清单摘要：`provider=x model=y effort=z`（空值给 default）。 }
function ModelSelectionText(const AProviderFamily, AModel, AEffort: string): string;

{ 三级来源单源：CLI 显式 > 会话记录 > 配置（空串层级跳过）。
  provider 实例缺省只在其后兜底，不进本函数（装配层按需追加）。 }
function PickSelectionValue(const ACli, ASession, AConfig: string): string;

implementation

function PickSelectionValue(const ACli, ASession, AConfig: string): string;
begin
  if ACli <> '' then
    Exit(ACli);
  if ASession <> '' then
    Exit(ASession);
  Result := AConfig;
end;

function StartsWith(const AStr, APrefix: string): Boolean; inline;
begin
  Result := (System.Length(APrefix) > 0) and
    (System.Length(AStr) >= System.Length(APrefix)) and
    (System.Copy(AStr, 1, System.Length(APrefix)) = APrefix);
end;

function CanonicalProviderFamily(const AName: string): string;
begin
  Result := LowerCase(Trim(AName));
  if (Result = 'anthropic_messages') or (Result = 'claude') then
    Exit('anthropic');
  if Result = 'openai' then
    Exit('openai_compat');
  if Result = 'xai' then
    Exit('grok');
end;

function ProviderModelFamily(const AName: string): string;
begin
  Result := CanonicalProviderFamily(AName);
  if (Result = 'openai_compat') or (Result = 'openai_responses') then
    Result := 'openai';
end;

function ModelFamilyOf(const AModel: string): string;
var
  L: string;
begin
  L := LowerCase(Trim(AModel));
  if L = '' then
    Exit('');
  if StartsWith(L, 'claude') then
    Exit('anthropic');
  if StartsWith(L, 'gpt') or StartsWith(L, 'o1') or StartsWith(L, 'o3') or
    StartsWith(L, 'o4') or StartsWith(L, 'chatgpt') then
    Exit('openai');
  if StartsWith(L, 'gemini') then
    Exit('gemini');
  if StartsWith(L, 'grok') then
    Exit('grok');
  if L = 'fake-model' then
    Exit('fake');
  if L = 'replay' then
    Exit('replay');
  Result := '';
end;

function SplitFamilyQualifiedModel(const ASpec: string;
  out AFamily, AModel: string): Boolean;
var
  LSpec, LFamily: string;
  P, LColon, LSlash: Integer;
begin
  Result := False;
  AFamily := '';
  AModel := '';
  LSpec := Trim(ASpec);
  { 取最早的分隔符：`openai/gpt-4o` 与 `openai:gpt-4o` 同义；
    `openai:org/model` 由冒号先断（余部保留内部 `/`）。 }
  LColon := Pos(':', LSpec);
  LSlash := Pos('/', LSpec);
  if LColon = 0 then
    P := LSlash
  else if LSlash = 0 then
    P := LColon
  else if LColon < LSlash then
    P := LColon
  else
    P := LSlash;
  if P <= 1 then
    Exit;
  LFamily := CanonicalProviderFamily(System.Copy(LSpec, 1, P - 1));
  { 仅已知族名算限定式：`ollama:qwen3` 这类自定义模型名保持裸名透传。 }
  if (LFamily <> 'anthropic') and (LFamily <> 'openai_compat') and
    (LFamily <> 'openai_responses') and (LFamily <> 'gemini') and
    (LFamily <> 'grok') and (LFamily <> 'fake') and (LFamily <> 'replay') then
    Exit;
  AModel := Trim(System.Copy(LSpec, P + 1, MaxInt));
  if AModel = '' then
    Exit;
  AFamily := LFamily;
  Result := True;
end;

function NormalizeEffort(const AEffort: string): string;
begin
  Result := LowerCase(Trim(AEffort));
end;

function ValidateEffort(const AEffort: string; out AErr: string): Boolean;
var
  L: string;
begin
  L := NormalizeEffort(AEffort);
  AErr := '';
  if (L = '') or (L = CModelEffortLow) or (L = CModelEffortMedium) or
    (L = CModelEffortHigh) then
    Exit(True);
  AErr := 'invalid effort "' + AEffort + '" (expected low|medium|high, ' +
    'empty = provider default)';
  Result := False;
end;

function ValidateModelForProvider(const AProviderFamily, ASpec: string;
  out AModel, AErr: string): Boolean;
var
  LProvider, LFamily, LModel, LInferred: string;

  { 失败文案同源带可用清单（族缺省模型；未知族即空不追加）。 }
  procedure AppendChoices(const AFamily: string);
  var
    LChoices: TStringArray;
  begin
    LChoices := ModelChoices(AFamily, '');
    if System.Length(LChoices) > 0 then
      AErr := AErr + '; choices: ' + StringsJoin(LChoices, ', ');
  end;

begin
  AModel := '';
  AErr := '';
  LProvider := ProviderModelFamily(AProviderFamily);
  if Trim(ASpec) = '' then
  begin
    AErr := 'model name is empty';
    Exit(False);
  end;
  if SplitFamilyQualifiedModel(ASpec, LFamily, LModel) then
  begin
    if ProviderModelFamily(LFamily) <> LProvider then
    begin
      AErr := 'model "' + ASpec + '" selects provider "' + LFamily +
        '" but current provider is "' + LProvider +
        '"; use --provider ' + LFamily + ' or drop the family prefix';
      AppendChoices(LFamily);
      Exit(False);
    end;
    AModel := LModel;
    Exit(True);
  end;
  { 裸名：仅"可判定且属于另一族"才拒；未知前缀一律透传（自定义模型）。 }
  LInferred := ModelFamilyOf(ASpec);
  if (LInferred <> '') and (ProviderModelFamily(LInferred) <> LProvider) then
  begin
    AErr := 'model "' + ASpec + '" belongs to provider "' + LInferred +
      '" but current provider is "' + LProvider + '"';
    AppendChoices(LProvider);
    Exit(False);
  end;
  AModel := Trim(ASpec);
  Result := True;
end;

function FamilyDefaultModel(const AProviderFamily: string): string;
begin
  case ProviderModelFamily(AProviderFamily) of
    'anthropic': Result := CODE888_PROVIDER_DEFAULT_CLAUDE_MODEL;
    'openai': Result := CODE888_PROVIDER_DEFAULT_OPENAI_MODEL;
    'gemini': Result := CODE888_PROVIDER_DEFAULT_GEMINI_MODEL;
    'grok': Result := CODE888_PROVIDER_DEFAULT_GROK_MODEL;
    'fake': Result := CODE888_PROVIDER_DEFAULT_FAKE_MODEL;
    'replay': Result := CODE888_PROVIDER_DEFAULT_REPLAY_MODEL;
    else Result := '';
  end;
end;

function ModelChoices(const AProviderFamily, ACurrentModel: string): TStringArray;
  procedure AddUnique(const AValue: string);
  var
    I: Integer;
  begin
    if AValue = '' then
      Exit;
    for I := 0 to System.High(Result) do
      if Result[I] = AValue then
        Exit;
    System.SetLength(Result, System.Length(Result) + 1);
    Result[System.High(Result)] := AValue;
  end;
var
  LCurrent: string;
begin
  Result := nil;
  LCurrent := Trim(ACurrentModel);
  AddUnique(LCurrent);
  AddUnique(FamilyDefaultModel(AProviderFamily));
end;

function ModelSelectionText(const AProviderFamily, AModel, AEffort: string): string;
var
  LModel, LEffort, LFamily: string;
begin
  LFamily := ProviderModelFamily(AProviderFamily);
  if LFamily = '' then
    LFamily := 'unknown';
  LModel := Trim(AModel);
  if LModel = '' then
    LModel := 'default';
  LEffort := NormalizeEffort(AEffort);
  if LEffort = '' then
    LEffort := 'default';
  Result := 'provider=' + LFamily + ' model=' + LModel + ' effort=' + LEffort;
end;

end.
