unit code888.provider;
{**
 * TLLMProvider 门面 + 注册表（Phase 1 / D18 / D22）。
 * 无公开 HttpClient；真 HTTP 适配 Phase 2。
 *}

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils,
  code888.protocol;

type
  { P1 简化：文本角色消息；与 protocol Message 可互转 }
  TLLMMessage = record
    Role: string;
    Content: string;
  end;

  TLLMToolSpec = record
    Name: string;
  end;

  TLLMModel = record
    Id: string;
    DisplayName: string;
  end;

  TLLMProvider = interface
    ['{A7C88801-0D22-4F18-9B01-C0DE888F0001}']
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TLLMMessage;
      const Tools: array of TLLMToolSpec): TStream;
    function GetModels: specialize TArray<TLLMModel>;
  end;

procedure RegisterProvider(const Name: string; const Provider: TLLMProvider);
function ResolveProvider(const Name: string): TLLMProvider;
function ProviderRegistered(const Name: string): Boolean;
procedure ClearProviderRegistry;
function MessageToLLM(const Msg: TMessage): TLLMMessage;
function ReadStreamToString(Stream: TStream): string;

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
    raise Exception.Create('RegisterProvider: provider is nil');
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
  raise Exception.CreateFmt('ResolveProvider: unknown provider "%s"', [Name]);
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

function MessageToLLM(const Msg: TMessage): TLLMMessage;
var
  I: Integer;
  Acc: string;
begin
  Result.Role := RoleToStr(Msg.Role);
  Acc := '';
  for I := 0 to High(Msg.Parts) do
    if Msg.Parts[I].Kind = pkText then
    begin
      if Acc <> '' then
        Acc := Acc + #10;
      Acc := Acc + Msg.Parts[I].Text;
    end;
  Result.Content := Acc;
end;

function ReadStreamToString(Stream: TStream): string;
var
  SS: TStringStream;
begin
  if Stream = nil then
    Exit('');
  SS := TStringStream.Create('', TEncoding.UTF8);
  try
    Stream.Position := 0;
    SS.CopyFrom(Stream, Stream.Size);
    Result := SS.DataString;
  finally
    SS.Free;
  end;
end;

initialization
  SetLength(GRegistry, 0);

finalization
  ClearProviderRegistry;

end.
