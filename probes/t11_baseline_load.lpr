program t11_baseline_load;
{**
 * T-11 反回归门 A/B 基线探针（只读；临时会话目录自建自清）。
 *
 * 只调用稳定 API（LoadSession + Free），故同一份源码可分别编译到
 *   · T-11 前基线提交（8a54b236，DOM 折叠装载）
 *   · 当前工作树（单遍折叠装载）
 * 两臂在同一台机器、同一夹具、同一时段交替跑，用 CPU 时间比值验证
 * 「解析+折叠 CPU ≤ 基线 1/8」；墙钟同样记录。
 *
 * 使用：build/bin/t11_baseline_load <fixture.jsonl> <home> <tag> <reps>
 * 输出：RESULT base tag=<tag> rep=… load_ms=… cpu_ms=…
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
  code888.session;

{$I t11_cpu.inc}

function Fmt3(const V: Double): string;
begin
  Str(V:0:3, Result);
end;

procedure RunOnce(const AFixture, AHome, ATag: string; ARep: Integer);
var
  Sid, Dir: string;
  S: TSession;
  T0: TInstant;
  C0, C1: Double;
  LoadNs: Int64;
begin
  Sid := 'base-' + ATag + '-' + IntToStr(ARep);
  Dir := SessionPersistPath(AHome, 't11base', Sid);
  MkdirAll(Dir);
  CopyFile(AFixture, PathJoin([Dir, 'events.jsonl']));
  WriteFileText(PathJoin([Dir, 'meta.json']),
    '{"id":"' + Sid + '","workspace_key":"t11base",' +
    '"root":"/ws/probe","title":"base probe","event_count":0,' +
    '"message_count":0,"updated_at":"2026-10-19T00:00:00Z"}');
  C0 := SelfCpuMs;
  T0 := TInstant.Now;
  S := LoadSession(AHome, 't11base', Sid);
  LoadNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
  C1 := SelfCpuMs;
  S.Free;
  WriteLn('RESULT base tag=', ATag, ' rep=', ARep, ' load_ms=', Fmt3(LoadNs / 1e6),
    ' cpu_ms=', Fmt3(C1 - C0));
  RemoveAll(Dir);
end;

var
  Fixture, Home, Tag: string;
  Reps, I: Integer;
begin
  if ParamCount < 3 then
  begin
    WriteLn('usage: t11_baseline_load <fixture.jsonl> <home> <tag> [reps]');
    Halt(2);
  end;
  Fixture := ParamStr(1);
  Home := ParamStr(2);
  Tag := ParamStr(3);
  if ParamCount >= 4 then
    Reps := StrToIntDef(ParamStr(4), 5)
  else
    Reps := 5;
  for I := 1 to Reps do
    RunOnce(Fixture, Home, Tag, I);
end.
