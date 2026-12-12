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
  nextpas.core.bytes,
  nextpas.core.exception,
  nextpas.core.platform.console,
  nextpas.core.platform.error,
  nextpas.core.thread.intf,
  nextpas.core.json,
  nextpas.core.json.value,
  code888.acp.protocol,
  code888.acp.host,
  code888.runtime.pool;

type
  TAcpFrameReader = class
  private
    FBuilder: TBytesBuilder;
    FBuffer: array[0..4095] of Byte;
    FOffset, FCount: SizeInt;
    FEOF: Boolean;
  public
    constructor Create;
    destructor Destroy; override;
    function ReadFrame(out ALine: string; out AFrameBytes: SizeUInt): Boolean;
  end;

  TAcpPoolExecutor = class(TInterfacedObject, IAcpExecutor)
  private
    FPool: IThreadPool;
  public
    constructor Create(const APool: IThreadPool);
    procedure Submit(const AJob: TAcpJobProc);
  end;

constructor TAcpFrameReader.Create;
begin
  inherited Create;
  FBuilder.Init(4096);
  FOffset := 0;
  FCount := 0;
  FEOF := False;
end;

destructor TAcpFrameReader.Destroy;
begin
  FBuilder.Done;
  inherited Destroy;
end;

function TAcpFrameReader.ReadFrame(out ALine: string;
  out AFrameBytes: SizeUInt): Boolean;
var
  ReadCount, LFIndex, SegmentLen, I: SizeInt;
  ReadError, ReadErrorRaw: Int32;
  Raw: TBytes;
begin
  ALine := '';
  AFrameBytes := 0;
  FBuilder.Clear;
  while True do
  begin
    if FOffset >= FCount then
    begin
      if FEOF then
      begin
        if FBuilder.Length = 0 then
          Exit(False);
        AFrameBytes := FBuilder.Length;
        Raw := FBuilder.TakeBytes;
        FBuilder.Init(4096);
        ALine := BytesToString(Raw);
        Exit(True);
      end;
      ReadCount := platform_console_read(0, @FBuffer[0], SizeOf(FBuffer));
      if ReadCount < 0 then
      begin
        platform_error_capture_last(ReadError, ReadErrorRaw);
        { Windows reports a closed stdin pipe as a broken-pipe error. }
        if ReadError = PLATFORM_ERR_PIPE then
        begin
          FEOF := True;
          Continue;
        end;
        raise ECore.Create('ACP stdin read failed');
      end;
      if ReadCount = 0 then
      begin
        FEOF := True;
        Continue;
      end;
      FOffset := 0;
      FCount := ReadCount;
    end;

    LFIndex := -1;
    for I := FOffset to FCount - 1 do
      if FBuffer[I] = 10 then
      begin
        LFIndex := I;
        Break;
      end;

    if LFIndex >= 0 then
    begin
      SegmentLen := LFIndex - FOffset;
      if SizeUInt(SegmentLen) > kAcpMaxFrameBytes - FBuilder.Length then
        raise ECore.Create('ACP input frame exceeds 4 MiB limit');
      if SegmentLen > 0 then
        FBuilder.AppendBytes(@FBuffer[FOffset], SizeUInt(SegmentLen));
      FOffset := LFIndex + 1;
      AFrameBytes := FBuilder.Length;
      Raw := FBuilder.TakeBytes;
      FBuilder.Init(4096);
      if (Length(Raw) > 0) and (Raw[High(Raw)] = 13) then
        SetLength(Raw, Length(Raw) - 1);
      ALine := BytesToString(Raw);
      Exit(True);
    end;

    SegmentLen := FCount - FOffset;
    if SizeUInt(SegmentLen) > kAcpMaxFrameBytes - FBuilder.Length then
      raise ECore.Create('ACP input frame exceeds 4 MiB limit');
    if SegmentLen > 0 then
      FBuilder.AppendBytes(@FBuffer[FOffset], SizeUInt(SegmentLen));
    FOffset := FCount;
  end;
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
  Reader: TAcpFrameReader;
  Line: string;
  FrameBytes: SizeUInt;
begin
  Result := 0;
  Host := NewAcpRuntimeHost(ACfg);
  Pools := TPoolRegistry.Create;
  Pool := Pools.RegisterPool('acp:turn', 1, plcAux);
  Exec := TAcpPoolExecutor.Create(Pool);
  Srv := TAcpServer.Create(Host, @AcpWriteLine, Exec);
  Reader := nil;
  try
    Reader := TAcpFrameReader.Create;
    try
      try
        while Reader.ReadFrame(Line, FrameBytes) do
          Srv.HandleLine(Line, FrameBytes);
      except
        on E: TObject do
        begin
          WriteLn(StdErr, 'error: acp: ', CurrentExceptionMessage);
          Result := 2;
        end;
      end;
    finally
      Reader.Free;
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
