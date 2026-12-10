{ cli.acpops — `code888 acp` stdio loop (I01a).

  Reads newline-delimited JSON-RPC requests from stdin, writes JSON lines to
  stdout. Prompt turns run on one registry pool worker so the read loop can
  route session/request_permission responses back to the waiting turn. On EOF
  the loop drains active jobs for a bounded interval before returning. }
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

{ When stdin closes, wait briefly for the last turn; a still-running turn is
  cancelled (permission wait included) and joined so the pool is not destroyed
  underneath a worker. A stuck turn after cancel is abandoned to process exit. }
function DrainPromptJobs(Srv: TAcpServer): Boolean;
begin
  Result := Srv.WaitIdle(2000);
  if not Result then
  begin
    Srv.CancelActive;
    Result := Srv.WaitIdle(10000);
  end;
  if not Result then
    WriteLn(StdErr, 'warning: acp: prompt still running at EOF after cancel');
end;

function CliAcp(const ACfg: TConfig): Integer;
var
  Host: IAcpHost;
  Srv: TAcpServer;
  Pools: TPoolRegistry;
  Pool: IThreadPool;
  Exec: IAcpExecutor;
  Line: string;
  Drained: Boolean;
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
    Drained := DrainPromptJobs(Srv);
    Srv.Free;
    if Drained then
    begin
      Pools.ReleasePool('acp:turn');
      Pools.Free;
    end;
    { Undrained: leave pool/host references alive; process exit reclaims them
      instead of freeing memory a worker may still touch. }
  end;
end;

end.
