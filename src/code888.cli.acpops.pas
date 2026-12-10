{ cli.acpops — `code888 acp` stdio loop (I01a).

  Reads newline-delimited JSON-RPC requests from stdin, writes JSON lines to
  stdout. Prompt turns run on one registry pool worker so the read loop can
  route session/request_permission responses back to the waiting turn. On EOF
  the loop cancels after a grace period and joins jobs before returning. }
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
  nextpas.core.thread.intf,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.acp.protocol,
  code888.acp.host,
  code888.runtime.pool;

type
  TAcpPoolExecutor = class(TInterfacedObject, IAcpExecutor)
  private
    FPool: IThreadPool;
  public
    constructor Create(const APool: IThreadPool);
    procedure Submit(const AJob: TAcpJobProc);
  end;

constructor TAcpPoolExecutor.Create(const APool: IThreadPool);
begin
  inherited Create;
  FPool := APool;
end;

procedure TAcpPoolExecutor.Submit(const AJob: TAcpJobProc);
begin
  FPool.Submit(procedure
    begin
      AJob();
    end);
end;

procedure AcpWriteLine(const ALine: string);
begin
  WriteLn(ALine);
  Flush(Output);
end;

procedure AcpDrainWarning(const ALine: string);
begin
  WriteLn(StdErr, 'warning: ', ALine);
end;

function CliAcp(const ACfg: TConfig): Integer;
var
  Host: IAcpHost;
  Srv: TAcpServer;
  Pools: TPoolRegistry;
  Pool: IThreadPool;
  Exec: IAcpExecutor;
  Line: string;
begin
  Result := 0;
  Host := NewAcpRuntimeHost(ACfg);
  Pools := TPoolRegistry.Create;
  Pool := Pools.RegisterPool('acp:turn', 1, plcAux);
  Exec := TAcpPoolExecutor.Create(Pool);
  Srv := TAcpServer.Create(Host, @AcpWriteLine, Exec);
  try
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
        Result := 2;
      end;
    end;
  finally
    try
      Srv.Drain(2000, 10000, @AcpDrainWarning);
    finally
      Pool.Shutdown;
      Srv.Free;
      Pools.ReleasePool('acp:turn');
      Pools.Free;
    end;
  end;
end;

end.
