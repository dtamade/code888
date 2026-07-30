unit code888.provider;
{**
 * TLLMProvider 门面 + 注册表（D18 / D22）。
 * 出站：ILLMCompletion → 多次 TStreamDelta。
 * 禁止 uses FPC SysUtils。
 *}

{$I nextpas.core.settings.inc}

interface

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  code888.protocol;

type
  TLLMModel = record
    Id: string;
    DisplayName: string;
  end;

  ILLMCompletion = interface
    ['{A7C88801-0D22-4F18-9B01-C0DE888F0002}']
    function NextDelta(out Delta: TStreamDelta): Boolean;
    procedure Cancel;
  end;

  TLLMProvider = interface
    ['{A7C88801-0D22-4F18-9B01-C0DE888F0001}']
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TMessage;
      const Tools: array of TToolSpec): ILLMCompletion;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure RegisterProvider(const Name: string; const Provider: TLLMProvider);
function ResolveProvider(const Name: string): TLLMProvider;
function ProviderRegistered(const Name: string): Boolean;
procedure ClearProviderRegistry;
function DrainCompletion(const Comp: ILLMCompletion): specialize TArray<TStreamDelta>;

implementation

type
  TProviderEntry = record
    Name: string;
    Provider: TLLMProvider;
  end;

var
  GRegistry: array of TProviderEntry;

procedure RegisterProvider(const Name: string; const Provider: TLLMProvider);
var
  I, N: Integer;
  Key: string;
begin
  if Provider = nil then
    raise EInvalidArgument.Create('RegisterProvider: provider is nil');
  Key := LowerCase(Name);
  for I := 0 to High(GRegistry) do
  begin
    if GRegistry[I].Name = Key then
    begin
      GRegistry[I].Provider := Provider;
      Exit;
    end;
  end;
  N := Length(GRegistry);
  SetLength(GRegistry, N + 1);
  GRegistry[N].Name := Key;
  GRegistry[N].Provider := Provider;
end;

function ResolveProvider(const Name: string): TLLMProvider;
var
  I: Integer;
  Key: string;
begin
  Key := LowerCase(Name);
  for I := 0 to High(GRegistry) do
    if GRegistry[I].Name = Key then
      Exit(GRegistry[I].Provider);
  raise EInvalidArgument.Create('ResolveProvider: unknown provider "' + Name + '"');
end;

function ProviderRegistered(const Name: string): Boolean;
var
  I: Integer;
  Key: string;
begin
  Key := LowerCase(Name);
  Result := False;
  for I := 0 to High(GRegistry) do
    if GRegistry[I].Name = Key then
      Exit(True);
end;

procedure ClearProviderRegistry;
begin
  SetLength(GRegistry, 0);
end;

function DrainCompletion(const Comp: ILLMCompletion): specialize TArray<TStreamDelta>;
var
  D: TStreamDelta;
  N: Integer;
begin
  Result := nil;
  if Comp = nil then
    Exit;
  N := 0;
  while Comp.NextDelta(D) do
  begin
    SetLength(Result, N + 1);
    Result[N] := D;
    Inc(N);
  end;
end;

initialization
  SetLength(GRegistry, 0);

finalization
  ClearProviderRegistry;

end.
