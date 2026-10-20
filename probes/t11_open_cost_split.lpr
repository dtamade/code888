program t11_open_cost_split;
{**
 * T-11 装载成本剖面探针（只读；不写仓内产物，临时会话目录自建自清）。
 *
 * 目的：把 `LoadSession`（+ T-11 单遍折叠）的耗时拆成可解释的四段：
 *   ① ReadFileLines(events.jsonl)          —— 读行 + 行分割
 *   ② TryEventFromJSON × N                 —— 信封解析（每行一次）
 *   ③ TryMessageFromJSON × M               —— 消息 payload 解析（每条 append 一次）
 *   ④ LoadSession 全量                     —— 被测总时（含 ①②③ 与折叠/裁剪收口）
 *
 * 使用：
 *   build/bin/t11_open_cost_split <fixture.jsonl> [home] [reps]
 *   例：build/bin/t11_open_cost_split benchmarks/session/fixtures/session-63k.jsonl \
 *         build/probe-t11-split 3
 *
 * 输出：每轮一行机器可读 `RESULT split rep=… read_ms=… env_ms=… payload_ms=… load_ms=…`
 *      （并带装载观测面读数，证明单遍折叠路径生效）。
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.fs,
  nextpas.core.time.base,
  code888.protocol.types,
  code888.protocol.codec,
  code888.session;

{$I t11_cpu.inc}

const
  kWorkspaceKey = 't11split';

var
  GHome: string;

function MsOf(const ANs: Int64): Double; inline;
begin
  Result := ANs / 1e6;
end;

function Fmt3(const V: Double): string;
begin
  Str(V:0:3, Result);
end;

{ 单轮：独立会话目录（本进程从未打开 ⇒ 冷开语义） }
procedure RunOnce(const AFixture: string; ARep: Integer);
var
  Sid, Dir, EvPath, Err: string;
  Lines, Payloads: TStringArray;
  Ev: TEvent;
  M: TMessage;
  S: TSession;
  T0: TInstant;
  ReadNs, EnvNs, PayNs, LoadNs: Int64;
  N, NMsg, I: Integer;
  Stats: TSessionLoadStats;
  MsgCount, EvCount: Int64;
  Life: TSessionLife;
  C0, C1, C2, C3: Double;
begin
  Sid := 'split-' + IntToStr(ARep);
  Dir := SessionPersistPath(GHome, kWorkspaceKey, Sid);
  MkdirAll(Dir);
  EvPath := PathJoin([Dir, 'events.jsonl']);
  CopyFile(AFixture, EvPath);
  WriteFileText(PathJoin([Dir, 'meta.json']),
    '{"id":"' + Sid + '","workspace_key":"' + kWorkspaceKey +
    '","root":"/ws/probe","title":"split probe","event_count":0,' +
    '"message_count":0,"updated_at":"2026-10-19T00:00:00Z"}');

  { ① 读行 }
  C0 := SelfCpuMs;
  T0 := TInstant.Now;
  Lines := ReadFileLines(EvPath);
  ReadNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
  C1 := SelfCpuMs;

  { ② 信封解析（并把 message_appended 的 payload 收集出来给 ③ 用） }
  Payloads := nil;
  T0 := TInstant.Now;
  N := 0;
  for I := 0 to High(Lines) do
    if Lines[I] <> '' then
      if TryEventFromJSON(Lines[I], Ev, Err) then
      begin
        Inc(N);
        if Ev.Kind = EK_MESSAGE_APPENDED then
        begin
          SetLength(Payloads, Length(Payloads) + 1);
          Payloads[High(Payloads)] := string(Ev.Payload);
        end;
      end;
  EnvNs := TInstant.Now.DurationSince(T0).AsNanoseconds;

  { ③ 消息 payload 解析 }
  T0 := TInstant.Now;
  NMsg := 0;
  for I := 0 to High(Payloads) do
    if TryMessageFromJSON(Payloads[I], M, Err) then
      Inc(NMsg);
  PayNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
  C2 := SelfCpuMs;

  { ④ 全量装载（被测路径） }
  T0 := TInstant.Now;
  S := LoadSession(GHome, kWorkspaceKey, Sid);
  LoadNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
  C3 := SelfCpuMs;
  try
    Stats := S.LoadStats;
    MsgCount := S.MessageCount;
    EvCount := S.SnapshotOf('probe').EventCount;
    Life := S.Life;
  finally
    S.Free;
  end;

  WriteLn('RESULT split rep=', ARep, ' lines=', Length(Lines), ' events=', N,
    ' appends=', Length(Payloads), ' msgs_parsed=', NMsg,
    ' read_ms=', Fmt3(MsOf(ReadNs)), ' env_ms=', Fmt3(MsOf(EnvNs)),
    ' payload_ms=', Fmt3(MsOf(PayNs)), ' load_ms=', Fmt3(MsOf(LoadNs)),
    ' read_cpu_ms=', Fmt3(C1 - C0), ' parse_cpu_ms=', Fmt3(C2 - C1),
    ' load_cpu_ms=', Fmt3(C3 - C2),
    ' env_us_per_line=', Fmt3(EnvNs / 1000.0 / Length(Lines)),
    ' payload_us_per_msg=', Fmt3(PayNs / 1000.0 / (Length(Payloads) + 1)),
    ' stats_reads=', Stats.EventFileReads, ' stats_lines=', Stats.EventLinesParsed,
    ' stats_payloads=', Stats.MessagePayloadParses, ' stats_markers=', Stats.MarkersFolded,
    ' stats_folded=', Stats.FoldedMessages, ' msgcount=', MsgCount,
    ' evcount=', EvCount, ' life=', Ord(Life));
  RemoveAll(Dir);
end;

var
  Fixture: string;
  Reps, I: Integer;
begin
  if ParamCount < 1 then
  begin
    WriteLn('usage: t11_open_cost_split <fixture.jsonl> [home] [reps]');
    Halt(2);
  end;
  Fixture := ParamStr(1);
  if ParamCount >= 2 then
    GHome := ParamStr(2)
  else
    GHome := 'build/probe-t11-split';
  Reps := 1;
  if ParamCount >= 3 then
    Reps := StrToIntDef(ParamStr(3), 1);
  MkdirAll(GHome);
  WriteLn('PROBE fixture=', Fixture, ' home=', GHome, ' reps=', Reps,
    ' nproc_loadavg=', ReadFileText('/proc/loadavg'));
  for I := 1 to Reps do
    RunOnce(Fixture, I);
  WriteLn('PROBE done');
end.
