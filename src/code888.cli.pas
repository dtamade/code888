unit code888.cli;
{**
 * CLI 入口（Phase 1 / D22）：version / help / 未知命令 / analyze 桩。
 * 不直连 fs/git/http；不跑真 Turn（analyze 退出 2）。
 *}

{$mode objfpc}{$H+}

interface

uses
  code888.version;

type
  TCliCommand = (
    ccNone,
    ccVersion,
    ccHelp,
    ccAnalyze,
    ccServerLsp,
    ccUnknown
  );

  TCliStringArray = array of string;

function RunCli(const Args: array of string): Integer;
procedure PrintHelp;
function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray): Integer;

implementation

procedure PrintHelp;
begin
  WriteLn('Usage: code888 <command> [options]');
  WriteLn;
  WriteLn('Commands:');
  WriteLn('  version          Print version and exit');
  WriteLn('  help, --help     Show this help');
  WriteLn('  analyze …        (Phase 1 stub) parse ok, exit 2 not implemented');
  WriteLn('  server lsp …     (Phase 1 stub) parse ok, exit 2 not implemented');
  WriteLn;
  WriteLn('Exit codes: 0 ok | 1 usage | 2 runtime/unimplemented');
  WriteLn('Phase 1: FakeProvider empty-turn is via make test-phase1, not analyze yet.');
end;

function ParseCliCommand(const Args: array of string; out Cmd: TCliCommand;
  out Rest: TCliStringArray): Integer;
var
  I, N: Integer;
  A: string;
begin
  Cmd := ccNone;
  SetLength(Rest, 0);
  Result := 0;

  if Length(Args) = 0 then
  begin
    Cmd := ccHelp;
    Exit;
  end;

  A := Args[0];
  if (A = 'version') or (A = '--version') or (A = '-V') then
  begin
    Cmd := ccVersion;
    Exit;
  end;
  if (A = 'help') or (A = '--help') or (A = '-h') then
  begin
    Cmd := ccHelp;
    Exit;
  end;
  if A = 'analyze' then
  begin
    Cmd := ccAnalyze;
    N := Length(Args) - 1;
    SetLength(Rest, N);
    for I := 1 to High(Args) do
      Rest[I - 1] := Args[I];
    Exit;
  end;
  if A = 'server' then
  begin
    { server lsp … — P1 可解析 }
    if (Length(Args) >= 2) and (Args[1] = 'lsp') then
    begin
      Cmd := ccServerLsp;
      N := Length(Args) - 2;
      SetLength(Rest, N);
      for I := 2 to High(Args) do
        Rest[I - 2] := Args[I];
      Exit;
    end;
    Cmd := ccUnknown;
    Result := 1;
    Exit;
  end;

  Cmd := ccUnknown;
  Result := 1;
end;

function RunCli(const Args: array of string): Integer;
var
  Cmd: TCliCommand;
  Rest: TCliStringArray;
  ParseRc: Integer;
begin
  ParseRc := ParseCliCommand(Args, Cmd, Rest);
  if ParseRc <> 0 then
  begin
    WriteLn(StdErr, 'error: unknown or invalid command');
    PrintHelp;
    Exit(1);
  end;

  case Cmd of
    ccNone, ccHelp:
      begin
        PrintHelp;
        Exit(0);
      end;
    ccVersion:
      begin
        WriteLn(Code888VersionLine);
        Exit(0);
      end;
    ccAnalyze:
      begin
        WriteLn(StdErr, 'error: analyze is not implemented in Phase 1 (stub)');
        Exit(2);
      end;
    ccServerLsp:
      begin
        WriteLn(StdErr, 'error: server lsp is not implemented in Phase 1 (stub)');
        Exit(2);
      end;
    ccUnknown:
      begin
        WriteLn(StdErr, 'error: unknown command');
        Exit(1);
      end;
  else
    Exit(1);
  end;
end;

end.
