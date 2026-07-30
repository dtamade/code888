unit code888.provider.fake;
{**
 * FakeProvider（D22）：零网络；固定/脚本化文本流。
 *}

{$mode objfpc}{$H+}

interface

uses
  Classes, SysUtils,
  code888.provider;

type
  TFakeProvider = class(TInterfacedObject, TLLMProvider)
  private
    FAPIKey: string;
    FBaseURL: string;
    FReplyText: string;
  public
    constructor Create(const AReplyText: string = 'fake-reply');
    procedure SetAPIKey(const Key: string);
    procedure SetBaseURL(const URL: string);
    function ChatCompletion(const Messages: array of TLLMMessage;
      const Tools: array of TLLMToolSpec): TStream;
    function GetModels: specialize TArray<TLLMModel>;
    property ReplyText: string read FReplyText write FReplyText;
    property APIKey: string read FAPIKey;
    property BaseURL: string read FBaseURL;
  end;

procedure EnsureFakeRegistered(const ReplyText: string = 'fake-reply');

implementation

constructor TFakeProvider.Create(const AReplyText: string);
begin
  inherited Create;
  FReplyText := AReplyText;
  FAPIKey := '';
  FBaseURL := '';
end;

procedure TFakeProvider.SetAPIKey(const Key: string);
begin
  { 仅内存；不落盘 }
  FAPIKey := Key;
end;

procedure TFakeProvider.SetBaseURL(const URL: string);
begin
  FBaseURL := URL;
end;

function TFakeProvider.ChatCompletion(const Messages: array of TLLMMessage;
  const Tools: array of TLLMToolSpec): TStream;
var
  Body: string;
begin
  { 无网络：返回可读至 EOF 的内存流 }
  Body := FReplyText;
  if (Length(Messages) > 0) and (FReplyText = 'fake-echo') then
    Body := 'echo:' + Messages[High(Messages)].Content;
  Result := TStringStream.Create(Body, TEncoding.UTF8);
end;

function TFakeProvider.GetModels: specialize TArray<TLLMModel>;
begin
  SetLength(Result, 1);
  Result[0].Id := 'fake-model';
  Result[0].DisplayName := 'Fake Provider Model';
end;

procedure EnsureFakeRegistered(const ReplyText: string);
var
  P: TLLMProvider;
begin
  if ProviderRegistered('fake') then
    Exit;
  P := TFakeProvider.Create(ReplyText);
  RegisterProvider('fake', P);
end;

end.
