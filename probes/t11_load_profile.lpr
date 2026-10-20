program t11_load_profile;
{**
 * T-11 装载剖面探针（只读；临时会话目录自建自清）。
 *
 * 目的：把 `LoadSession` 全量单独跑一轮，供 callgrind 做函数级归属
 * （信封解析 / payload 解析 / 折叠 / 事件窗 / 释放各占比），
 * 不掺入任何探针自身的前置解析（与 t11_open_cost_split 的分段口径互补）。
 *
 * 使用：
 *   build/bin/t11_load_profile <fixture.jsonl> [home] [reps]
 *
 * 输出：每轮一行机器可读 `RESULT load rep=… load_ms=… stats_… msgcount=… evcount=…`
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
  code888.session;

{$I t11_cpu.inc}

type
  TSessionLoadStats = code888.session.TSessionLoadStats;

var
  GHome: string;

function Fmt3(const V: Double): string;
begin
  Str(V:0:3, Result);
end;

procedure RunOnce(const AFixture: string; ARep: Integer);
var
  Sid, Dir, Err: string;
  S: TSession;
  T0: TInstant;
  LoadNs: Int64;
  Stats: TSessionLoadStats;
  C0, C1: Double;
begin
  Sid := 'loadprof-' + IntToStr(ARep);
  Dir := SessionPersistPath(GHome, 't11loadprof', Sid);
  MkdirAll(Dir);
  CopyFile(AFixture, PathJoin([Dir, 'events.jsonl']));
  WriteFileText(PathJoin([Dir, 'meta.json']),
    '{"id":"' + Sid + '","workspace_key":"t11loadprof",' +
    '"root":"/ws/probe","title":"load profile","event_count":0,' +
    '"message_count":0,"updated_at":"2026-10-19T00:00:00Z"}');

  C0 := SelfCpuMs;
  T0 := TInstant.Now;
  try
    S := LoadSession(GHome, 't11loadprof', Sid);
  except
    on E: ESessionCorrupt do
    begin
      LoadNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
      WriteLn('RESULT load rep=', ARep, ' load_ms=', Fmt3(LoadNs / 1e6),
        ' LOADFAIL=', E.Message);
      RemoveAll(Dir);
      Halt(3);
    end;
  end;
  LoadNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
  C1 := SelfCpuMs;
  Stats := S.LoadStats;
  Err := IntToStr(S.MessageCount) + ':' + IntToStr(S.SnapshotOf('probe').EventCount);
  S.Free;

  WriteLn('RESULT load rep=', ARep, ' load_ms=', Fmt3(LoadNs / 1e6),
    ' cpu_ms=', Fmt3(C1 - C0),
    ' wait_ms=', Fmt3(LoadNs / 1e6 - (C1 - C0)),
    ' stats_reads=', Stats.EventFileReads, ' stats_lines=', Stats.EventLinesParsed,
    ' stats_payloads=', Stats.MessagePayloadParses,
    ' stats_markers=', Stats.MarkersFolded, ' stats_folded=', Stats.FoldedMessages,
    ' counts=', Err);
  RemoveAll(Dir);
end;

var
  Fixture: string;
  Reps, I: Integer;
begin
  if ParamCount < 1 then
  begin
    WriteLn('usage: t11_load_profile <fixture.jsonl> [home] [reps]');
    Halt(2);
  end;
  Fixture := ParamStr(1);
  if ParamCount >= 2 then
    GHome := ParamStr(2)
  else
    GHome := 'build/probe-t11-loadprof';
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
