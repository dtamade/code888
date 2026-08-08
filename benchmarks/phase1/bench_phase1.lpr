program bench_phase1;
{**
 * Phase 1 微基准 — nextpas.core.bench。
 * Fake delta 空转 / protocol 构造 / runtime fold；不测真网。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}
{$modeswitch anonymousfunctions}
{$modeswitch functionreferences}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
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
  GSuite: IBenchSuite;
  GResults: IBenchResults;

procedure BenchMakeTextMessage(const ACtx: IBenchContext);
var
  M: TMessage;
  I: Integer;
begin
  for I := 1 to 100 do
  begin
    M := MakeTextMessage('id', mrUser, 'hello world from phase1 bench');
    BenchBlackBoxInt64(Length(M.Parts[0].Text));
  end;
  ACtx.SetBytes(100 * 32);
end;

procedure BenchFakeChatCompletion(const ACtx: IBenchContext);
var
  Msgs: array of TMessage;
  Tools: array of TToolSpec;
  Comp: ILLMCompletion;
  Deltas: specialize TArray<TStreamDelta>;
  I: Integer;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'ping');
  SetLength(Tools, 0);
  for I := 1 to 50 do
  begin
    Comp := GFake.ChatCompletion(Msgs, Tools);
    Deltas := DrainCompletion(Comp);
    BenchBlackBoxInt64(Length(Deltas));
  end;
  ACtx.SetBytes(50 * 16);
end;

procedure BenchRuntimeEmptyTurn(const ACtx: IBenchContext);
var
  I: Integer;
  Snap: TSessionSnapshot;
begin
  for I := 1 to 10 do
  begin
    if GSess <> nil then
      GSess.Free;
    GSess := TSession.Create('bench-sess');
    GRt.BindSession(GSess, False);
    GRt.SetProvider(GFake);
    GRt.RunTurnText('bench turn');
    Snap := GRt.GetState;
    BenchBlackBoxInt64(Snap.MessageCount);
  end;
  ACtx.SetBytes(10 * 64);
end;

begin
  ClearProviderRegistry;
  GFake := TFakeProvider.Create('bench-reply');
  RegisterProvider('fake', GFake);
  GSess := nil;
  GRt := TRuntime.Create;
  try
    GSuite := TBenchSuite.Create('phase1');
    GSuite
      .Add('protocol.MakeTextMessage', @BenchMakeTextMessage)
      .Add('provider.Fake.ChatCompletion.deltas', @BenchFakeChatCompletion)
      .Add('runtime.RunTurn.FoldStreamDeltas', @BenchRuntimeEmptyTurn);
    GResults := GSuite.Run;
    GResults := nil;
  finally
    GRt.Free;
    if GSess <> nil then
      GSess.Free;
    ClearProviderRegistry;
  end;
end.
