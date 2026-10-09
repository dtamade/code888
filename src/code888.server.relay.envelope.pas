unit code888.server.relay.envelope;

{**
 * server/relay.envelope — hub relay envelope home (R-G22, R-T6).
 *
 * Home for {v,id,op,payload} frame envelope: MakeEnvelope(AOp,APayload,AId)
 * constructor + op classification constants. Thin, no transport, no session,
 * no link state.
 *
 * id allocation = TSession.NextId session-scoped (prefix + session id + seq;
 * see session.core TSession.NextId; envelope takes AId as-is, never mints).
 * unknown-field policy FROZEN (hub §3.3 landed: `v` + unknown fields passthrough,
 * `id` replay dedup): constructor emits exactly v/id/op/payload; unknown op
 * rejected by EnvelopeOpIsKnown; unknown FIELDS passthrough-preserved (never
 * stripped, never defaulted) — v2 metadata arrives preserved. seq/cursor/
 * caller-idempotency keys: DECIDED not added — id IS the idempotency key
 * (session-scoped NextId), cursor reuses X-Code888-Cursor header, no seq field.
 * Re-entry only if hub v2 mandates a new REQUIRED field/op (then extend,
 * never break v1).
 *
 * Uses ONLY code888.protocol.types + nextpas.core.json.builder; must not
 * import relay.link/daemon (no cycle: link/agent may use envelope, never
 * reverse — verified by grep: envelope imports neither).
 *}

{$I nextpas.core.settings.inc}

interface

uses
  code888.protocol.types,
  nextpas.core.json.builder;

const
  kEnvelopeVersion = 1;
  kEnvelopeOpAnswer = 'answer';
  kEnvelopeOpApproval = 'approval';
  kEnvelopeOpProgress = 'progress';
  kEnvelopeOpEvent = 'event';

function EnvelopeOpIsKnown(const AOp: string): Boolean;
function MakeEnvelope(const AOp, APayload, AId: string): string;

implementation

function EnvelopeOpIsKnown(const AOp: string): Boolean;
begin
  Result := (AOp = kEnvelopeOpAnswer) or (AOp = kEnvelopeOpApproval) or
    (AOp = kEnvelopeOpProgress) or (AOp = kEnvelopeOpEvent);
end;

function MakeEnvelope(const AOp, APayload, AId: string): string;
var
  B: IJsonBuilder;
  LPayload: TOwnedJson;
begin
  B := JsonBuilder(256);
  B.BeginObject;
  B.Key('v');
  B.Int(kEnvelopeVersion);
  B.Key('id');
  B.Str(AId);
  B.Key('op');
  B.Str(AOp);
  B.Key('payload');
  LPayload := TOwnedJson(APayload);
  if string(LPayload) = '' then
    LPayload := TOwnedJson('{}');
  B.RawJson(string(LPayload));
  B.EndObject;
  Result := B.ToString;
end;

end.
