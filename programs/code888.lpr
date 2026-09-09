program code888;
{**
 * code888 CLI 入口（Phase 1）。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.thread.init,
  SysUtils,
  code888.cli;

var
  Args: array of string;
  I: Integer;
  Code: Integer;
begin
  SetLength(Args, ParamCount);
  for I := 1 to ParamCount do
    Args[I - 1] := ParamStr(I);

  Code := RunCli(Args);
  Halt(Code);
end.
