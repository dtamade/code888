unit code888.provider.catalog;

{**
 * provider catalog (A03a, schema v1).
 *
 * Builtin, static table for the 10 registered provider names. It is a
 * display/capability source, never a routing gate: unknown models stay
 * passthrough (LR-61) and are reported as unknown by `models`.
 *
 * 0.3.0 has no provider `/models` refresh; the cache/refresh shape is
 * reserved for 0.4 (A03b). Prices are per million tokens in USD and are
 * marked known=false when no published baseline is available.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  code888.provider.model;

type
  TModelCapability = (
    mcTools,
    mcImages,
    mcReasoning,
    mcCompaction
  );
  TModelCapabilitySet = set of TModelCapability;

  TModelPrice = record
    InputPerMTok: Double;
    OutputPerMTok: Double;
    { A05h: 独立缓存单价。0 = 该 provider 未给独立价，成本估算按 input
      单价保守回退（不伪造折扣）。 }
    CacheReadPerMTok: Double;
    CacheWritePerMTok: Double;
    Currency: string;
    Known: Boolean;
  end;

  TCatalogEntry = record
    Provider: string;          { canonical provider family }
    Model: string;
    ContextTokens: Int64;
    MaxOutputTokens: Int64;
    Efforts: TStringArray;     { empty = effort not advertised }
    Capabilities: TModelCapabilitySet;
    Price: TModelPrice;
    Source: string;            { builtin | provider (0.4) }
    IsDefault: Boolean;
  end;
  TCatalogEntryArray = array of TCatalogEntry;

const
  kCatalogSchemaVersion = 1;

{ Static builtin catalog (stable order: provider, then default first). }
function BuiltinCatalog: TCatalogEntryArray;

{ Resolve an exact model for a provider family/alias. Unknown model returns
  False (passthrough); callers must not reject it. }
function CatalogResolve(const AProvider, AModel: string;
  out AEntry: TCatalogEntry): Boolean;

{ Models advertised for one provider (canonical family; aliases accepted). }
function CatalogModelsForProvider(const AProvider: string): TStringArray;

{ Family default entry ('' when the provider is unknown). }
function CatalogDefaultForProvider(const AProvider: string): TCatalogEntry;

{ Default model name for a provider ('' when unknown). }
function CatalogDefaultModel(const AProvider: string): string;

function CatalogCapabilityName(ACapability: TModelCapability): string;
function CatalogCapabilityNames(const ACaps: TModelCapabilitySet): TStringArray;

{ JSON schema v1 (unknown_passthrough=true). AProvider='' emits the full
  catalog; otherwise only canonical-family entries. }
function CatalogJson: string;
function CatalogJsonForProvider(const AProvider: string): string;

implementation

uses
  nextpas.core.json.builder,
  code888.version;

function MakeEntry(const AProvider, AModel: string;
  AContext, AMaxOutput: Int64; const AEfforts: TStringArray;
  ACaps: TModelCapabilitySet; AInput, AOutput: Double;
  ACacheRead, ACacheWrite: Double; APriceKnown: Boolean;
  AIsDefault: Boolean): TCatalogEntry;
begin
  Result := Default(TCatalogEntry);
  Result.Provider := AProvider;
  Result.Model := AModel;
  Result.ContextTokens := AContext;
  Result.MaxOutputTokens := AMaxOutput;
  Result.Efforts := AEfforts;
  Result.Capabilities := ACaps;
  Result.Price.InputPerMTok := AInput;
  Result.Price.OutputPerMTok := AOutput;
  Result.Price.CacheReadPerMTok := ACacheRead;
  Result.Price.CacheWritePerMTok := ACacheWrite;
  Result.Price.Currency := 'USD';
  Result.Price.Known := APriceKnown;
  Result.Source := 'builtin';
  Result.IsDefault := AIsDefault;
end;

function MakeStrArray(const AValues: array of string): TStringArray;
var
  I: Integer;
begin
  Result := nil;
  SetLength(Result, Length(AValues));
  for I := 0 to High(AValues) do
    Result[I] := AValues[I];
end;

function EffortTriple: TStringArray;
begin
  Result := MakeStrArray([CModelEffortLow, CModelEffortMedium, CModelEffortHigh]);
end;

function BudgetedCaps: TModelCapabilitySet;
begin
  Result := [mcTools, mcImages, mcReasoning, mcCompaction];
end;

function TextCaps: TModelCapabilitySet;
begin
  Result := [mcTools, mcReasoning, mcCompaction];
end;

function BuiltinCatalog: TCatalogEntryArray;
begin
  Result := nil;
  SetLength(Result, 10);
  Result[0] := MakeEntry('anthropic', 'claude-sonnet-4-20250514',
    200000, 8192, EffortTriple, BudgetedCaps, 3.0, 15.0, 0.30, 3.75, True, True);
  Result[1] := MakeEntry('anthropic', 'claude-opus-4-20250514',
    200000, 8192, EffortTriple, BudgetedCaps, 15.0, 75.0, 1.50, 18.75, True, False);
  Result[2] := MakeEntry('openai_compat', 'gpt-4o-mini',
    128000, 16384, MakeStrArray([CModelEffortLow, CModelEffortHigh]),
    BudgetedCaps, 0.15, 0.60, 0.075, 0.0, True, True);
  Result[3] := MakeEntry('openai_compat', 'gpt-4o',
    128000, 16384, MakeStrArray([CModelEffortLow, CModelEffortHigh]),
    BudgetedCaps, 2.50, 10.00, 1.25, 0.0, True, False);
  Result[4] := MakeEntry('openai_responses', 'gpt-4o-mini',
    128000, 16384, MakeStrArray([CModelEffortLow, CModelEffortHigh]),
    BudgetedCaps, 0.15, 0.60, 0.075, 0.0, True, True);
  Result[5] := MakeEntry('gemini', 'gemini-2.5-flash',
    1000000, 8192, EffortTriple, BudgetedCaps, 0.30, 0.60, 0.0, 0.0, True, True);
  Result[6] := MakeEntry('gemini', 'gemini-2.5-pro',
    1000000, 8192, EffortTriple, BudgetedCaps, 1.25, 5.00, 0.0, 0.0, True, False);
  Result[7] := MakeEntry('grok', 'grok-beta',
    131072, 8192, MakeStrArray([CModelEffortLow, CModelEffortHigh]),
    TextCaps, 0.0, 0.0, 0.0, 0.0, False, True);
  Result[8] := MakeEntry('fake', CODE888_PROVIDER_DEFAULT_FAKE_MODEL,
    0, 0, nil, [], 0.0, 0.0, 0.0, 0.0, False, True);
  Result[9] := MakeEntry('replay', CODE888_PROVIDER_DEFAULT_REPLAY_MODEL,
    0, 0, nil, [], 0.0, 0.0, 0.0, 0.0, False, True);
end;

function CatalogResolve(const AProvider, AModel: string;
  out AEntry: TCatalogEntry): Boolean;
var
  LProv: string;
  LCatalog: TCatalogEntryArray;
  I: Integer;
begin
  Result := False;
  AEntry := Default(TCatalogEntry);
  if (AProvider = '') or (AModel = '') then
    Exit;
  LProv := CanonicalProviderFamily(AProvider);
  LCatalog := BuiltinCatalog;
  for I := 0 to High(LCatalog) do
    if (LCatalog[I].Provider = LProv) and (LCatalog[I].Model = AModel) then
    begin
      AEntry := LCatalog[I];
      Exit(True);
    end;
end;

function CatalogModelsForProvider(const AProvider: string): TStringArray;
var
  LProv: string;
  LCatalog: TCatalogEntryArray;
  I, N: Integer;
begin
  Result := nil;
  LProv := CanonicalProviderFamily(AProvider);
  LCatalog := BuiltinCatalog;
  SetLength(Result, Length(LCatalog));
  N := 0;
  for I := 0 to High(LCatalog) do
    if LCatalog[I].Provider = LProv then
    begin
      Result[N] := LCatalog[I].Model;
      Inc(N);
    end;
  SetLength(Result, N);
end;

function CatalogDefaultForProvider(const AProvider: string): TCatalogEntry;
var
  LProv: string;
  LCatalog: TCatalogEntryArray;
  I: Integer;
begin
  Result := Default(TCatalogEntry);
  LProv := CanonicalProviderFamily(AProvider);
  LCatalog := BuiltinCatalog;
  for I := 0 to High(LCatalog) do
    if (LCatalog[I].Provider = LProv) and LCatalog[I].IsDefault then
    begin
      Result := LCatalog[I];
      Exit;
    end;
end;

function CatalogDefaultModel(const AProvider: string): string;
var
  LEntry: TCatalogEntry;
begin
  LEntry := CatalogDefaultForProvider(AProvider);
  Result := LEntry.Model;
end;

function CatalogCapabilityName(ACapability: TModelCapability): string;
begin
  case ACapability of
    mcTools: Result := 'tools';
    mcImages: Result := 'images';
    mcReasoning: Result := 'reasoning';
    mcCompaction: Result := 'compaction';
  end;
end;

function CatalogCapabilityNames(const ACaps: TModelCapabilitySet): TStringArray;
var
  I, N: Integer;
  LCaps: array[0..3] of TModelCapability = (mcTools, mcImages, mcReasoning, mcCompaction);
begin
  Result := nil;
  SetLength(Result, 4);
  N := 0;
  for I := 0 to High(LCaps) do
    if LCaps[I] in ACaps then
    begin
      Result[N] := CatalogCapabilityName(LCaps[I]);
      Inc(N);
    end;
  SetLength(Result, N);
end;

procedure EmitEntry(const B: IJsonBuilder; const AEntry: TCatalogEntry);
var
  J: Integer;
  LNames: TStringArray;
begin
  B.BeginObject;
  B.StrField('provider', AEntry.Provider);
  B.StrField('model', AEntry.Model);
  B.Key('context_tokens');
  B.Int(AEntry.ContextTokens);
  B.Key('max_output_tokens');
  B.Int(AEntry.MaxOutputTokens);
  B.Key('efforts');
  B.BeginArray;
  for J := 0 to High(AEntry.Efforts) do
    B.Str(AEntry.Efforts[J]);
  B.EndArray;
  B.Key('capabilities');
  B.BeginArray;
  LNames := CatalogCapabilityNames(AEntry.Capabilities);
  for J := 0 to High(LNames) do
    B.Str(LNames[J]);
  B.EndArray;
  B.Key('price');
  B.BeginObject;
  B.Key('input_per_mtok');
  B.Float(AEntry.Price.InputPerMTok);
  B.Key('output_per_mtok');
  B.Float(AEntry.Price.OutputPerMTok);
  B.Key('cache_read_per_mtok');
  B.Float(AEntry.Price.CacheReadPerMTok);
  B.Key('cache_write_per_mtok');
  B.Float(AEntry.Price.CacheWritePerMTok);
  B.StrField('currency', AEntry.Price.Currency);
  B.Key('known');
  B.Bool(AEntry.Price.Known);
  B.EndObject;
  B.StrField('source', AEntry.Source);
  B.Key('default');
  B.Bool(AEntry.IsDefault);
  B.EndObject;
end;

function CatalogJsonFiltered(const AProvider: string): string;
var
  B: IJsonBuilder;
  LCatalog: TCatalogEntryArray;
  LProv: string;
  I: Integer;
begin
  B := JsonBuilder;
  B.BeginObject;
  B.Key('schema_version');
  B.Int(kCatalogSchemaVersion);
  B.Key('unknown_passthrough');
  B.Bool(True);
  B.Key('models');
  B.BeginArray;
  LCatalog := BuiltinCatalog;
  LProv := CanonicalProviderFamily(AProvider);
  for I := 0 to High(LCatalog) do
    if (AProvider = '') or (LCatalog[I].Provider = LProv) then
      EmitEntry(B, LCatalog[I]);
  B.EndArray;
  B.EndObject;
  Result := B.ToString;
end;

function CatalogJson: string;
begin
  Result := CatalogJsonFiltered('');
end;

function CatalogJsonForProvider(const AProvider: string): string;
begin
  Result := CatalogJsonFiltered(AProvider);
end;

end.
