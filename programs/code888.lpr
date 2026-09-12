program code888;
{**
 * code888 CLI 入口（Phase 1）。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.thread.init,
  nextpas.core.exception,
  code888.cli;

var
  Args: array of string;
  I: Integer;
  Code: Integer;
begin
  SetLength(Args, ParamCount);
  for I := 1 to ParamCount do
    Args[I - 1] := ParamStr(I);

  try
    Code := RunCli(Args);
  except
    on E: Exception do
    begin
      WriteLn(StdErr, 'error: ', E.Message);
      Code := 2;
    end;
  end;
  Halt(Code);
end.
