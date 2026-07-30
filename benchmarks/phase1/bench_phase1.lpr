program bench_phase1;
{**
 * Phase 1 微基准 — 使用 nextpas.core.bench。
 * 测 Fake 空转 / protocol 构造；不测真网、不测 TUI。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}
{$modeswitch anonymousfunctions}
{$modeswitch functionreferences}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  Classes,
  SysUtils,
  nextpas.core.bench,
  nextpas.core.time.base,
  nextpas.core.bench.base,
  code888.protocol,
  code888.session,
  code888.provider,
  code888.provider.fake,
  code888.runtime;

var
  GFake: TLLMProvider;
  GSess: TSession;
  GRt: TRuntime;

procedure BenchMakeTextMessage(const ACtx: IBenchContext);
var
  M: TMessage;
  I: Integer;
begin
  for I := 1 to 100 do
  begin
    M := MakeTextMessage('id', 'user', 'hello world from phase1 bench');
    BenchBlackBoxInt64(Length(M.Parts[0].Text));
  end;
  ACtx.SetBytes(100 * 32);
end;

procedure BenchFakeChatCompletion(const ACtx: IBenchContext);
var
  Msgs: array of TLLMMessage;
  Tools: array of TLLMToolSpec;
  Stream: TStream;
  Body: string;
  I: Integer;
begin
  SetLength(Msgs, 1);
  Msgs[0].Role := 'user';
  Msgs[0].Content := 'ping';
  SetLength(Tools, 0);
  for I := 1 to 50 do
  begin
    Stream := GFake.ChatCompletion(Msgs, Tools);
    try
      Body := ReadStreamToString(Stream);
      BenchBlackBoxInt64(Length(Body));
    finally
      Stream.Free;
    end;
  end;
  ACtx.SetBytes(50 * 16);
end;

procedure BenchRuntimeEmptyTurn(const ACtx: IBenchContext);
var
  I: Integer;
  Snap: TSessionSnapshot;
begin
  { 每轮新建 session，避免消息轨无限增长污染计时 }
  for I := 1 to 10 do
  begin
    if GSess <> nil then
      GSess.Free;
    GSess := TSession.Create('bench-sess');
    GRt.BindSession(GSess, False);
    GRt.SetProvider(GFake);
    GRt.RunTurnText('bench user text');
    Snap := GRt.GetState;
    BenchBlackBoxInt64(Snap.MessageCount);
  end;
  ACtx.SetBytes(10 * 64);
end;

var
  LResults: IBenchResults;
  LMinMs: Int64;
begin
  { CI/本地默认可短跑；BENCH_MIN_MS 可加长 }
  LMinMs := 200;
  if GetEnvironmentVariable('BENCH_MIN_MS') <> '' then
    LMinMs := StrToInt64Def(GetEnvironmentVariable('BENCH_MIN_MS'), 200);

  ClearProviderRegistry;
  EnsureFakeRegistered('bench-fake-reply');
  GFake := ResolveProvider('fake');
  GRt := TRuntime.Create;
  GSess := nil;
  try
    WriteLn('=== code888 Phase 1 bench (nextpas.core.bench) ===');
    LResults := TBenchSuite.Create('code888.phase1')
      .SetMinDuration(TDuration.FromMilliseconds(LMinMs))
      .SetMinSamples(5)
      .SetWarmupIters(1)
      .Add('protocol.MakeTextMessage/x100', @BenchMakeTextMessage)
      .Add('provider.Fake.ChatCompletion/x50', @BenchFakeChatCompletion)
      .Add('runtime.RunTurnText/x10', @BenchRuntimeEmptyTurn)
      .Run;
    WriteLn(LResults.PrintToConsole);
  finally
    GRt.Free;
    if GSess <> nil then
      GSess.Free;
    ClearProviderRegistry;
  end;
end.
