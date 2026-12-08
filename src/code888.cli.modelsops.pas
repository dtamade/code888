unit code888.cli.modelsops;

{**
 * `code888 models [--provider <name>] [--format plain|json]` (A03a).
 *
 * Read-only catalog print. It never routes or rejects a model: unknown model
 * names remain passthrough (LR-61); `--provider` only filters the catalog view
 * and rejects an unknown provider name.
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.cli.base;

function CliModels(const AProviderArg: string; const ARest: array of string;
  const AFmt: string): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  code888.provider.catalog,
  code888.provider.model;

function JoinList(const AValues: TStringArray): string;
var
  I: Integer;
begin
  Result := '';
  for I := 0 to High(AValues) do
  begin
    if I > 0 then
      Result := Result + ',';
    Result := Result + AValues[I];
  end;
end;

function BoolText(const AValue: Boolean): string;
begin
  if AValue then
    Result := 'true'
  else
    Result := 'false';
end;

function ProviderHasModels(const AProvider: string): Boolean;
var
  LModels: TStringArray;
begin
  LModels := CatalogModelsForProvider(AProvider);
  Result := Length(LModels) > 0;
end;

procedure PrintHeader;
begin
  WriteLn('provider', #9, 'model', #9, 'context_tokens', #9,
    'max_output_tokens', #9, 'efforts', #9, 'capabilities', #9,
    'price_in_per_mtok', #9, 'price_out_per_mtok', #9, 'currency', #9,
    'price_known', #9, 'source', #9, 'default');
end;

procedure PrintEntry(const AEntry: TCatalogEntry);
begin
  WriteLn(AEntry.Provider, #9, AEntry.Model, #9,
    IntToStr(AEntry.ContextTokens), #9,
    IntToStr(AEntry.MaxOutputTokens), #9,
    JoinList(AEntry.Efforts), #9,
    JoinList(CatalogCapabilityNames(AEntry.Capabilities)), #9,
    FloatToStrF(AEntry.Price.InputPerMTok, 4), #9,
    FloatToStrF(AEntry.Price.OutputPerMTok, 4), #9,
    AEntry.Price.Currency, #9,
    BoolText(AEntry.Price.Known), #9,
    AEntry.Source, #9,
    BoolText(AEntry.IsDefault));
end;

function CliModels(const AProviderArg: string; const ARest: array of string;
  const AFmt: string): Integer;
var
  LProvider: string;
  LProviderSeen: Boolean;
  I: Integer;
  LCatalog: TCatalogEntryArray;
  LCanonical: string;
begin
  if Length(ARest) > 0 then
  begin
    WriteLn(StdErr, 'error: models: unknown argument: ', ARest[0]);
    Exit(1);
  end;
  LProvider := Trim(AProviderArg);
  LProviderSeen := LProvider <> '';
  LCanonical := '';
  if LProviderSeen then
  begin
    LCanonical := CanonicalProviderFamily(LProvider);
    if not ProviderHasModels(LCanonical) then
    begin
      WriteLn(StdErr, 'error: unknown provider: ', LProvider);
      Exit(1);
    end;
  end;

  if AFmt = 'json' then
  begin
    if LProviderSeen then
      WriteLn(CatalogJsonForProvider(LCanonical))
    else
      WriteLn(CatalogJson);
    Exit(0);
  end;

  PrintHeader;
  LCatalog := BuiltinCatalog;
  for I := 0 to High(LCatalog) do
    if (not LProviderSeen) or (LCatalog[I].Provider = LCanonical) then
      PrintEntry(LCatalog[I]);
  Result := 0;
end;

end.
