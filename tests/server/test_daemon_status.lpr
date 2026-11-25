program test_daemon_status;

{**
 * `code888 daemon status` 纯渲染层门（server 模块）。
 *
 * 只测渲染与判据，不测拨号（那是 cli.serverops 的接线，另由 RPC 门覆盖）：
 *   ① 三态行文稳定（reachable/unreachable/error）且带具名原因；
 *   ② plain 与 json 同源（同一 probe 两式字段一致，不漂移）；
 *   ③ notify 子面按 daemon 实际字段渲染，缺失时显式 n/a（不编造 0）；
 *   ④ 不可达/错误给下一步动作提示（用户知道该做什么）。
 *}

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.json,
  nextpas.core.json.types,
  nextpas.core.json.value,
  nextpas.core.json.builder,
  code888.cli.daemonstatus;

var
  T: TTestSuite;

function Probe(const AState, ATarget, AResultJson, AFailure: string;
  ACode: Integer; AElapsed: Int64): TDaemonStatusProbe;
begin
  Result.State := AState;
  Result.Target := ATarget;
  Result.ResultJson := AResultJson;
  Result.Failure := AFailure;
  Result.ErrorCode := ACode;
  Result.ElapsedMs := AElapsed;
end;

{ daemon 真实 control/status 形状（含 MC5 notify 段）。 }
function StatusJson(const ASessions: Integer; const ANState: string;
  ASent, ASuppressed, AFailed, APending, ADropped, AExhausted: Int64): string;
var
  B: IJsonBuilder;
begin
  B := JsonBuilder(512);
  B.BeginObject;
  B.Key('version'); B.Str('0.1.0');
  B.Key('authed'); B.Bool(True);
  B.Key('sessions'); B.BeginArray; B.EndArray;
  B.Key('subscribed'); B.Bool(False);
  B.Key('notify');
  B.BeginObject;
  B.Key('state'); B.Str(ANState);
  B.Key('sessions'); B.Int(ASessions);
  B.Key('sent'); B.Int(ASent);
  B.Key('suppressed'); B.Int(ASuppressed);
  B.Key('failed'); B.Int(AFailed);
  B.Key('pending'); B.Int(APending);
  B.Key('pending_dropped'); B.Int(ADropped);
  B.Key('retry_exhausted'); B.Int(AExhausted);
  B.Key('evictions'); B.Int(0);
  B.Key('skips'); B.BeginObject; B.EndObject;
  B.Key('failures'); B.BeginObject; B.EndObject;
  B.EndObject;
  B.EndObject;
  Result := B.ToString;
end;

procedure TestDaemonStatusLineStates;
var
  L: string;
begin
  L := DaemonStatusLine(Probe(kDaemonStatusReachable, '/tmp/d.sock', '{}', '', 0, 12));
  CheckEqual('daemon: state=reachable target=/tmp/d.sock elapsed_ms=12', L,
    'reachable line stable');

  L := DaemonStatusLine(Probe(kDaemonStatusUnreachable, '/tmp/d.sock', '',
    'no daemon socket', 0, 3));
  CheckTrue(Pos('state=unreachable', L) > 0, 'unreachable state named');
  CheckTrue(Pos('reason=no daemon socket', L) > 0, 'reason carried');

  L := DaemonStatusLine(Probe(kDaemonStatusError, '127.0.0.1:7788', '',
    'unauthorized', -32001, 8));
  CheckTrue(Pos('state=error', L) > 0, 'error state named');
  CheckTrue(Pos('code=-32001', L) > 0, 'error code carried');
  CheckTrue(Pos('reason=unauthorized', L) > 0, 'error reason carried');

  { 未知耗时（-1）不出 elapsed_ms，避免输出 -1 假数据。 }
  L := DaemonStatusLine(Probe(kDaemonStatusReachable, '/s', '{}', '', 0, -1));
  CheckTrue(Pos('elapsed_ms', L) = 0, 'unknown elapsed omitted');
end;

procedure TestDaemonStatusJsonMirrorsLine;
var
  P: TDaemonStatusProbe;
  Raw: string;
  D: IJsonDocument;
  V: TJsonValue;
begin
  P := Probe(kDaemonStatusReachable, '/tmp/d.sock',
    StatusJson(2, 'registered', 5, 3, 1, 0, 0, 0), '', 0, 7);
  Raw := DaemonStatusJson(P);
  D := JsonParse(Raw);
  CheckFalse(D.HasError, 'json parses');
  CheckEqual('reachable', D.Root.Get('state').AsStr.ToString, 'state mirrored');
  CheckEqual('/tmp/d.sock', D.Root.Get('target').AsStr.ToString, 'target mirrored');
  CheckEqual(Int64(7), D.Root.Get('elapsedMs').AsInt, 'elapsed mirrored');
  CheckEqual(Int64(0), D.Root.Get('errorCode').AsInt, 'no error code');
  V := D.Root.Get('status');
  CheckTrue(V.IsValid and V.IsObject, 'status embedded as object');
  CheckEqual('registered', V.Get('notify').Get('state').AsStr.ToString,
    'daemon status embedded verbatim');

  { 不可达：status 为 null（脚本据 state 判空，不留假对象）。 }
  Raw := DaemonStatusJson(Probe(kDaemonStatusUnreachable, '/tmp/d.sock', '',
    'no daemon socket', 0, 2));
  D := JsonParse(Raw);
  V := D.Root.Get('status');
  CheckTrue(V.IsValid and (V.Kind = jnkNull), 'unreachable status is null');
  CheckEqual('unreachable', D.Root.Get('state').AsStr.ToString, 'state unreachable');
  CheckEqual('no daemon socket', D.Root.Get('failure').AsStr.ToString,
    'failure mirrored');
end;

procedure TestDaemonStatusSessionsCount;
var
  J: string;
begin
  J := StatusJson(0, 'unknown', 0, 0, 0, 0, 0, 0);
  CheckEqual(Int64(0), DaemonStatusSessionsCount(J), 'empty list → 0');
  { 非数组/缺席：-1（不编造 0，否则「未知」与「零会话」不可区分）。 }
  CheckEqual(Int64(-1), DaemonStatusSessionsCount('{"sessions":3}'),
    'non-array → -1');
  CheckEqual(Int64(-1), DaemonStatusSessionsCount('{}'), 'absent → -1');
  CheckEqual(Int64(-1), DaemonStatusSessionsCount(''), 'empty json → -1');
end;

procedure TestDaemonStatusNotifyFields;
var
  J: string;
begin
  J := StatusJson(1, 'registered', 5, 3, 1, 2, 4, 6);
  CheckEqual(Int64(5), DaemonStatusNotifyInt(J, 'sent'), 'sent read');
  CheckEqual(Int64(3), DaemonStatusNotifyInt(J, 'suppressed'), 'suppressed read');
  CheckEqual(Int64(1), DaemonStatusNotifyInt(J, 'failed'), 'failed read');
  CheckEqual(Int64(2), DaemonStatusNotifyInt(J, 'pending'), 'pending read');
  CheckEqual(Int64(4), DaemonStatusNotifyInt(J, 'pending_dropped'), 'dropped read');
  CheckEqual(Int64(6), DaemonStatusNotifyInt(J, 'retry_exhausted'), 'exhausted read');
  CheckEqual('registered', DaemonStatusNotifyState(J), 'notify state read');

  { 缺失/坏输入：一律 -1 / ''，绝不编造 0。 }
  CheckEqual(Int64(-1), DaemonStatusNotifyInt('{}', 'sent'), 'absent → -1');
  CheckEqual(Int64(-1), DaemonStatusNotifyInt('not json', 'sent'), 'bad json → -1');
  CheckEqual(Int64(-1), DaemonStatusNotifyInt('', 'sent'), 'empty → -1');
  CheckEqual('', DaemonStatusNotifyState('{}'), 'absent state → empty');
  { 存在字段可读；缺席字段 → -1（不编造）。 }
  CheckEqual(Int64(3), DaemonStatusIntField('{"sessions":3}', 'sessions'),
    'existing int field read');
  CheckEqual(Int64(-1), DaemonStatusIntField('{"sessions":3}', 'sessionsCount'),
    'absent field → -1');
  CheckEqual(Int64(-1), DaemonStatusIntField('{"x":"str"}', 'x'),
    'non-int field → -1');
end;

procedure TestDaemonStatusDetailLines;
var
  L: TStringArray;
begin
  L := DaemonStatusDetailLines(Probe(kDaemonStatusReachable, '/s',
    StatusJson(1, 'registered', 5, 3, 1, 2, 4, 6), '', 0, 1));
  CheckEqual(4, Length(L), 'four detail lines');
  CheckEqual('sessions: 0 known', L[0], 'sessions summary line');
  CheckEqual('notify: state=registered', L[1], 'notify state line');
  CheckEqual('notify: sent=5 suppressed=3 failed=1', L[2], 'counters line');
  CheckEqual('notify: pending=2 dropped=4 exhausted=6', L[3], 'queue line');

  { 未装配渠道：显式 n/a，不假装 registered/0。 }
  L := DaemonStatusDetailLines(Probe(kDaemonStatusReachable, '/s',
    '{"version":"0.1.0"}', '', 0, 1));
  CheckTrue(Pos('n/a', L[1]) > 0, 'missing notify rendered as n/a');
  CheckTrue(Pos('unavailable', L[2]) > 0, 'missing counters explicit');
  CheckTrue(Pos('unavailable', L[0]) > 0, 'missing sessions explicit');

  { 不可达/错误：给动作提示（用户知道下一步）。 }
  L := DaemonStatusDetailLines(Probe(kDaemonStatusUnreachable, '/s', '',
    'no daemon socket', 0, 1));
  CheckEqual(1, Length(L), 'one hint line');
  CheckTrue(Pos('code888 server daemon', L[0]) > 0, 'start hint names the command');
  L := DaemonStatusDetailLines(Probe(kDaemonStatusError, '/s', '',
    'unauthorized', -32001, 1));
  CheckTrue(Pos('rejected', L[0]) > 0, 'error hint explains');
end;

{ ── C 刀：doctor 行投影（纯）── }
procedure TestDaemonDoctorRow;
var
  Row: TDaemonDoctorRow;
begin
  Row := DoctorRowFromProbe(Probe(kDaemonStatusReachable, '/tmp/d.sock', '{}',
    '', 0, 1));
  CheckTrue(Row.Ok, 'reachable → Ok');
  CheckTrue(Pos('running at /tmp/d.sock', Row.Detail) = 1, 'detail names target');

  { 可达且有 notify 段：顺手带一行摘要（同一快照，不额外拨号）。 }
  Row := DoctorRowFromProbe(Probe(kDaemonStatusReachable, '/tmp/d.sock',
    StatusJson(1, 'registered', 5, 3, 1, 0, 0, 0), '', 0, 1));
  CheckTrue(Row.Ok, 'reachable with notify → Ok');
  CheckTrue(Pos('notify state=registered', Row.Detail) > 0,
    'notify state carried: ' + Row.Detail);

  { 不可达：不 Ok，但 Detail 必须给出「下一步动作」，doctor 据此只 warn。 }
  Row := DoctorRowFromProbe(Probe(kDaemonStatusUnreachable, '/tmp/d.sock', '',
    'no daemon socket', 0, 1));
  CheckFalse(Row.Ok, 'unreachable → not Ok');
  CheckTrue(Pos('optional', Row.Detail) > 0, 'unreachable marked optional');
  CheckTrue(Pos('code888 server daemon', Row.Detail) > 0,
    'hint names the command');

  { 错误（鉴权拒绝）：不 Ok，Detail 说明被拒。 }
  Row := DoctorRowFromProbe(Probe(kDaemonStatusError, '/tmp/d.sock', '',
    'invalid token', -32001, 1));
  CheckFalse(Row.Ok, 'error → not Ok');
  CheckTrue(Pos('rejected', Row.Detail) > 0, 'error explains rejection');
end;

begin
  T := TTestSuite.Create('server/daemon.status (cli daemon status)');
  T.Test('daemon status line states', @TestDaemonStatusLineStates);
  T.Test('daemon status json mirrors line', @TestDaemonStatusJsonMirrorsLine);
  T.Test('daemon status sessions count', @TestDaemonStatusSessionsCount);
  T.Test('daemon status notify fields', @TestDaemonStatusNotifyFields);
  T.Test('daemon status detail lines', @TestDaemonStatusDetailLines);
  T.Test('daemon doctor row projector', @TestDaemonDoctorRow);
  if not T.Run then
    Halt(1);
end.
