{ code888.cli.errorsops — `errors list`（LR-45 目录的机器可读出口） }

unit code888.cli.errorsops;

{$I nextpas.core.settings.inc}

interface

function CliErrors(const ARest: array of string; const AFmt: string): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.json.builder,
  code888.errors;

function CliErrors(const ARest: array of string; const AFmt: string): Integer;
var
  B: IJsonBuilder;
  I: Integer;
  E: TErrorInfo;
begin
  if (Length(ARest) = 0) or (ARest[0] <> 'list') then
  begin
    WriteLn(StdErr, 'error: errors requires list');
    Exit(1);
  end;
  if Length(ARest) > 1 then
  begin
    WriteLn(StdErr, 'error: errors list takes no options');
    Exit(1);
  end;
  if (AFmt <> 'plain') and (AFmt <> 'json') then
  begin
    WriteLn(StdErr, 'error: errors list only supports --format plain|json');
    Exit(1);
  end;
  if AFmt = 'json' then
  begin
    B := JsonBuilder(1024);
    B.BeginObject;
    B.Key('errorCount');
    B.Int(ErrorCount);
    B.Key('errors');
    B.BeginArray;
    for I := 0 to ErrorCount - 1 do
    begin
      E := ErrorAt(I);
      B.BeginObject;
      B.Key('code'); B.Str(E.Code);
      B.Key('scope'); B.Str(E.Scope);
      B.Key('retryable'); B.Bool(E.Retryable);
      B.Key('rpcCode'); B.Int(E.RpcCode);
      B.Key('httpStatus'); B.Int(E.HttpStatus);
      B.Key('message'); B.Str(E.Message);
      B.Key('action'); B.Str(E.Action);
      B.EndObject;
    end;
    B.EndArray;
    B.EndObject;
    WriteLn(B.ToString);
  end
  else
    for I := 0 to ErrorCount - 1 do
    begin
      E := ErrorAt(I);
      WriteLn(E.Code + #9 + E.Scope + #9 + BoolToStr(E.Retryable) + #9 +
        IntToStr(E.RpcCode) + #9 + IntToStr(E.HttpStatus) + #9 + E.Message);
    end;
  Exit(0);
end;

end.
