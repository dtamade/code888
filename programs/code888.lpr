program code888;
{**
 * code888 CLI 入口（Phase 1）。
 *}

{$mode objfpc}{$H+}

uses
  nextpas.core.thread.init,
  SysUtils,
  nextpas.core.base,
  code888.cli;

var
  Args: array of string;
  I: Integer;
  Code: Integer;
begin
  { 触达 core facade，确认 unit path（S0） }
  if NEXTPAS_CORE_VERSION = '' then
  begin
    WriteLn(StdErr, 'error: nextpas.core not linked');
    Halt(2);
  end;

  SetLength(Args, ParamCount);
  for I := 1 to ParamCount do
    Args[I - 1] := ParamStr(I);

  Code := RunCli(Args);
  Halt(Code);
end.
