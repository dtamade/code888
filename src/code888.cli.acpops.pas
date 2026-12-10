{ cli.acpops — `code888 acp` stdio loop (I01a golden slice).

  Reads newline-delimited JSON-RPC requests from stdin, writes JSON lines to
  stdout. The ACP host runs real code888 sessions/runtime with tools off in
  this slice; permission prompts and editor UI parity remain later I01a work. }
unit code888.cli.acpops;

{$I nextpas.core.settings.inc}

interface

uses
  code888.config;

function CliAcp(const ACfg: TConfig): Integer;

implementation

uses
  nextpas.core.base,
  nextpas.core.exception,
  code888.acp.protocol,
  code888.acp.host;

procedure AcpWriteLine(const ALine: string);
begin
  WriteLn(ALine);
  Flush(Output);
end;

function CliAcp(const ACfg: TConfig): Integer;
var
  Host: IAcpHost;
  Srv: TAcpServer;
  Line: string;
begin
  Host := NewAcpRuntimeHost(ACfg);
  Srv := TAcpServer.Create(Host, @AcpWriteLine);
  try
    while not EOF do
    begin
      ReadLn(Line);
      Srv.HandleLine(Line);
    end;
  except
    on E: TObject do
    begin
      WriteLn(StdErr, 'error: acp: ', CurrentExceptionMessage);
      Exit(2);
    end;
  end;
  Result := 0;
end;

end.
