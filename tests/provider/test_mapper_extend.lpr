program test_mapper_extend;

{**
 * D3 K10c 4th mapper test-double: the three product mappers
 * (responses/chat/anthropic via code888.provider.reqmapping) share the same
 * input shape (array of TMessage); a fourth test-double mapper plugs into a
 * local name-keyed registry without touching product code, proving the
 * extension point. Also gates K10 sampling rulings (adopt/defer, retry top,
 * jitter, doom isolation, server passthrough).
 */}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.test,
  code888.protocol,
  code888.provider,
  code888.provider.reqmapping,
  code888.provider.sampling;

var
  T: TTestSuite;

type
  TMapperFn = function(const AMsgs: array of TMessage): string;

function MapResponsesDouble(const AMsgs: array of TMessage): string;
begin
  Result := 'responses:' + IntToStr(Length(AMsgs));
end;

function MapChatDouble(const AMsgs: array of TMessage): string;
begin
  Result := 'chat:' + IntToStr(Length(AMsgs));
end;

function MapAnthropicDouble(const AMsgs: array of TMessage): string;
begin
  Result := 'anthropic:' + IntToStr(Length(AMsgs));
end;

{ K10c 4th mapper test-double (not product code): same shape, new name. }
function MapFourthDouble(const AMsgs: array of TMessage): string;
begin
  Result := 'fourth:' + IntToStr(Length(AMsgs));
end;

var
  GNames: array of string;
  GFns: array of TMapperFn;

procedure RegMapper(const AName: string; AFn: TMapperFn);
var
  I: Integer;
begin
  for I := 0 to High(GNames) do
    if GNames[I] = AName then
    begin
      GFns[I] := AFn;
      Exit;
    end;
  SetLength(GNames, Length(GNames) + 1);
  SetLength(GFns, Length(GFns) + 1);
  GNames[High(GNames)] := AName;
  GFns[High(GFns)] := AFn;
end;

function CallMapper(const AName: string;
  const AMsgs: array of TMessage): string;
var
  I: Integer;
begin
  for I := 0 to High(GNames) do
    if GNames[I] = AName then
      Exit(GFns[I](AMsgs));
  Result := '';
end;

procedure TestFourthMapperExtend;
var
  Msgs: array of TMessage;
begin
  SetLength(GNames, 0);
  SetLength(GFns, 0);
  RegMapper('responses', @MapResponsesDouble);
  RegMapper('chat', @MapChatDouble);
  RegMapper('anthropic', @MapAnthropicDouble);
  SetLength(Msgs, 2);
  Msgs[0] := MakeTextMessage('m1', mrUser, 'hi');
  Msgs[1] := MakeTextMessage('m2', mrAssistant, 'yo');
  CheckEqual('responses:2', CallMapper('responses', Msgs), 'responses mapped');
  CheckEqual('chat:2', CallMapper('chat', Msgs), 'chat mapped');
  { Extend without touching the three: 4th double plugs in by name. }
  RegMapper('fourth-test', @MapFourthDouble);
  CheckEqual('fourth:2', CallMapper('fourth-test', Msgs), 'fourth extends');
  CheckEqual('responses:2', CallMapper('responses', Msgs), 'existing stable');
end;

procedure TestProductMappersShape;
var
  Msgs: array of TMessage;
  R1, R2, R3: Integer;
begin
  SetLength(Msgs, 1);
  Msgs[0] := MakeTextMessage('u', mrUser, 'ping');
  R1 := Length(MapResponsesMessages(Msgs));
  R2 := Length(MapChatMessages(Msgs));
  R3 := Length(MapAnthropicMessages(Msgs));
  CheckTrue((R1 = 1) and (R2 = 1) and (R3 = 1), 'three mappers same shape');
end;

procedure TestSamplingRulings;
var
  J1, J2: Int64;
  Base, Iso: TCompletionOptions;
begin
  CheckTrue(SamplingRequestCompressionRuling = arDefer, 'compression defer');
  CheckTrue(SamplingPrewarmRuling = arAdopt, 'prewarm adopt');
  CheckTrue(SamplingLayerRuling(slPrewarm) = arAdopt, 'layer prewarm adopt');
  CheckTrue(SamplingLayerRuling(slCompression) = arDefer, 'layer compression defer');
  CheckEqual('adopt', AdaptRulingToStr(arAdopt), 'adopt str');
  CheckEqual('prewarm', SamplingLayerToStr(slPrewarm), 'prewarm str');
  CheckEqual(Int64(0), Int64(SamplingRetryTop(-3)), 'retry top clamps');
  CheckEqual(Int64(2), Int64(SamplingRetryTop(2)), 'retry top keeps');
  J1 := SamplingJitterMs(2000, 1);
  J2 := SamplingJitterMs(2000, 1);
  CheckTrue((J1 >= 1800) and (J1 <= 2200), 'jitter 10pct');
  CheckEqual(J1, J2, 'jitter deterministic');
  Base := DefaultCompletionOptions;
  Base.Model := 'm';
  Iso := SamplingDoomIsolated(Base, 1);
  Iso.Model := 'changed';
  CheckEqual('m', Base.Model, 'doom per-attempt isolated');
  CheckEqual(Int64(-1), SamplingServerSignal(-1), 'no signal stays -1');
  CheckEqual(Int64(10000), SamplingServerSignal(99999), 'signal capped');
  CheckEqual(Int64(1500), SamplingServerSignal(1500), 'signal passthrough');
end;

procedure TestSamplingCapForward;
begin
  CheckEqual(LLMClampRetryHintMs(-1), SamplingServerSignal(-1), 'sentinel forward -1');
  CheckEqual(Int64(-1), SamplingServerSignal(-1), 'sentinel stays -1');
  CheckEqual(LLMClampRetryHintMs(1500), SamplingServerSignal(1500), 'cap forward passthrough');
  CheckEqual(LLMClampRetryHintMs(99999), SamplingServerSignal(99999), 'cap forward equivalence');
  CheckEqual(Int64(10000), SamplingServerSignal(99999), 'cap 10s frozen');
end;

procedure TestEstimateImageExcluded;
var
  TextOnly, WithImage, ImageOnly: array of TMessage;
  Parts: array of TPart;
begin
  SetLength(TextOnly, 1);
  TextOnly[0] := MakeTextMessage('t', mrUser, 'abcd');
  SetLength(Parts, 2);
  Parts[0] := MakeTextPart('abcd');
  Parts[1] := MakeImagePart('data:image/png;base64,AAA');
  SetLength(WithImage, 1);
  WithImage[0] := MakeMessage('m', mrUser, Parts);
  SetLength(Parts, 1);
  Parts[0] := MakeImagePart('data:image/png;base64,AAA');
  SetLength(ImageOnly, 1);
  ImageOnly[0] := MakeMessage('i', mrUser, Parts);
  CheckEqual(EstimateMessageTokens(TextOnly), EstimateMessageTokens(WithImage), 'image uncounted');
  CheckEqual(Int64(1), EstimateMessageTokens(WithImage), 'text 4 chars 1 token with image');
  CheckEqual(Int64(0), EstimateMessageTokens(ImageOnly), 'image only zero');
end;

begin
  T := TTestSuite.Create('mapper-extend');
  T.Test('fourth mapper extends', @TestFourthMapperExtend);
  T.Test('product mappers shape', @TestProductMappersShape);
  T.Test('sampling rulings', @TestSamplingRulings);
  T.Test('sampling cap forward', @TestSamplingCapForward);
  T.Test('estimate image excluded', @TestEstimateImageExcluded);
  if not T.Run then
    Halt(1);
end.
