program test_catalog;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.text.conv,
  code888.provider.catalog,
  code888.provider.model,
  code888.version;

var
  T: TTestSuite;

procedure TestBuiltinShape;
var
  C: TCatalogEntryArray;
  I: Integer;
begin
  C := BuiltinCatalog;
  CheckEqual(10, Length(C), 'builtin entries');
  for I := 0 to High(C) do
  begin
    Check(C[I].Provider <> '', 'provider non-empty');
    Check(C[I].Model <> '', 'model non-empty');
    CheckEqual('builtin', C[I].Source, 'builtin source');
    if C[I].ContextTokens < 0 then
      Check(False, 'context non-negative');
    if C[I].MaxOutputTokens < 0 then
      Check(False, 'output non-negative');
    CheckEqual('USD', C[I].Price.Currency, 'price currency');
  end;
end;

procedure TestDefaultPerAlias;
const
  Aliases: array[0..9] of string = (
    'anthropic', 'anthropic_messages', 'claude', 'openai', 'openai_compat',
    'openai_responses', 'gemini', 'grok', 'fake', 'replay');
var
  I: Integer;
  D: TCatalogEntry;
  E: TCatalogEntry;
begin
  for I := 0 to High(Aliases) do
  begin
    D := CatalogDefaultForProvider(Aliases[I]);
    Check(D.Model <> '', 'default model for ' + Aliases[I]);
    Check(D.IsDefault, 'default flag for ' + Aliases[I]);
    Check(CatalogResolve(Aliases[I], D.Model, E), 'resolve default for ' + Aliases[I]);
  end;
end;

procedure TestUnknownPassthrough;
var
  E: TCatalogEntry;
begin
  Check(not CatalogResolve('openai_compat', 'my-custom-model', E),
    'unknown model is not in catalog');
  Check(not CatalogResolve('', 'gpt-4o-mini', E), 'empty provider not resolved');
  Check(not CatalogResolve('no-such-provider', 'gpt-4o-mini', E),
    'unknown provider not resolved');
end;

procedure TestCapabilitiesAndPrices;
var
  E: TCatalogEntry;
  N: TStringArray;
begin
  Check(CatalogResolve('anthropic', 'claude-sonnet-4-20250514', E),
    'resolve claude default');
  N := CatalogCapabilityNames(E.Capabilities);
  Check(Pos('tools', N[0] + N[1] + N[2] + N[3]) > 0, 'claude tools capability');
  Check(E.Price.Known, 'claude price known');
  Check(E.Price.InputPerMTok > 0, 'claude input price');
  { A05h：缓存单价随 catalog 公布；写价高于读价。 }
  Check(E.Price.CacheReadPerMTok > 0, 'claude cache read price');
  Check(E.Price.CacheWritePerMTok > E.Price.CacheReadPerMTok,
    'claude cache write price above read');

  Check(CatalogResolve('gemini', 'gemini-2.5-flash', E), 'resolve gemini');
  CheckEqual(Int64(1000000), E.ContextTokens, 'gemini context');
  Check(E.Price.CacheReadPerMTok = 0.0, 'gemini cache read fallback 0');
  Check(E.Price.CacheWritePerMTok = 0.0, 'gemini cache write fallback 0');
  Check(Pos('images', CatalogCapabilityNames(E.Capabilities)[0] +
    CatalogCapabilityNames(E.Capabilities)[1] +
    CatalogCapabilityNames(E.Capabilities)[2] +
    CatalogCapabilityNames(E.Capabilities)[3]) > 0, 'gemini image capability');

  Check(CatalogResolve('grok', 'grok-beta', E), 'resolve grok');
  Check(not E.Price.Known, 'grok price marked unknown');
end;

procedure TestJsonSchema;
var
  S: string;
  Doc: IJsonDocument;
  Root: TJsonValue;
  Models: TJsonValue;
  First: TJsonValue;
begin
  S := CatalogJson;
  Check(Pos('"schema_version"', S) > 0, 'json has schema_version');
  Check(Pos('"unknown_passthrough":true', S) > 0, 'json passthrough flag');
  Doc := JsonParse(S);
  Check(not Doc.HasError, 'catalog json parses');
  Root := Doc.Root;
  CheckEqual(Int64(kCatalogSchemaVersion), JsonIntField(Root, 'schema_version', -1),
    'schema version');
  Check(JsonBoolField(Root, 'unknown_passthrough', False), 'passthrough true');
  Models := Root.ObjectGet('models');
  Check(Models.IsArray, 'models is array');
  CheckEqual(10, Integer(Models.ArrayLen), 'models array count');
  First := Models.ArrayGet(0);
  Check(First.IsObject, 'model entry is object');
  Check(JsonStrField(First, 'provider', '') <> '', 'entry provider');
  Check(JsonStrField(First, 'model', '') <> '', 'entry model');
end;

begin
  T := TTestSuite.Create('code888.provider.catalog');
  T.Test('builtin shape', @TestBuiltinShape);
  T.Test('default per registered alias', @TestDefaultPerAlias);
  T.Test('unknown model passthrough', @TestUnknownPassthrough);
  T.Test('capabilities and prices', @TestCapabilitiesAndPrices);
  T.Test('json schema v1', @TestJsonSchema);
  if not T.Run then
    Halt(1);
end.
