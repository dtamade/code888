program t11_fold_cost;
{**
 * T-11 折叠成本剖面（只读；临时会话目录自建自清）。
 *
 * 目的：把 `LoadSession` 实测里 `load_ms - read_ms - env_ms - payload_ms` 的
 * 残差拆开，单独计「折叠环」成本：FoldSessionEvents 全量折（messages/life/bind
 * 单环）在 63k 事件上的耗时与吞吐（`us/event`），以及事件数组物化本身的成本。
 *
 * 使用：
 *   build/bin/t11_fold_cost <fixture.jsonl> [reps]
 *
 * 输出：每轮一行 `RESULT fold rep=… parse_ms=… fold_ms=… us_per_event=… msgs=…`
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
  nextpas.core.text.view,
  code888.protocol.types,
  code888.protocol.codec,
  code888.session.pure;

function Fmt3(const V: Double): string;
begin
  Str(V:0:3, Result);
end;

var
  GLines: TStringArray;
  GEvs: array of TEvent;
  GLinesNos: array of Integer;
  GN: Integer;

procedure LoadEvents(const APath: string);
var
  I: Integer;
  E: TEvent;
  Err: string;
begin
  GLines := ReadFileLines(APath);
  GN := Length(GLines);
  SetLength(GEvs, GN);
  SetLength(GLinesNos, GN);
  for I := 0 to GN - 1 do
  begin
    if not TryEventFromView(TStringView.FromStr(GLines[I]), E, Err) then
    begin
      WriteLn('EVFAIL line=', I + 1, ' err=[', Err, ']');
      Halt(1);
    end;
    GEvs[I] := E;
    GLinesNos[I] := I + 1;
  end;
end;

procedure RunOnce(const APath: string; ARep: Integer);
var
  T0: TInstant;
  ParseNs, FoldNs: Int64;
  I: Integer;
  Msgs: TMessageList;
  St: TFoldState;
  Outc: TSessionFoldOutcome;
  Evs: array of TEvent;
begin
  T0 := TInstant.Now;
  LoadEvents(APath);
  ParseNs := TInstant.Now.DurationSince(T0).AsNanoseconds;

  { 物化拷贝：LoadEvents 已含解析；这里再测一次纯切片拷贝口径 }
  T0 := TInstant.Now;
  SetLength(Evs, GN);
  for I := 0 to GN - 1 do
    Evs[I] := GEvs[I];
  WriteLn('RESULT copyslice rep=', ARep, ' copy_ms=',
    Fmt3(TInstant.Now.DurationSince(T0).AsNanoseconds / 1e6));

  St := Default(TFoldState);
  SetLength(Msgs, 0);
  T0 := TInstant.Now;
  if not FoldSessionEvents(Evs, GLinesNos, Msgs, St, Outc) then
  begin
    WriteLn('FOLDFAIL rep=', ARep, ' line=', Outc.LineNo, ' err=[', Outc.Err, ']');
    Halt(2);
  end;
  FoldNs := TInstant.Now.DurationSince(T0).AsNanoseconds;
  WriteLn('RESULT fold rep=', ARep, ' parse_ms=', Fmt3(ParseNs / 1e6),
    ' fold_ms=', Fmt3(FoldNs / 1e6),
    ' us_per_event=', Fmt3(FoldNs / 1e3 / GN),
    ' events=', GN, ' msgs=', Outc.MessageCount);
end;

var
  Reps, I: Integer;
begin
  if ParamCount < 1 then
  begin
    WriteLn('usage: t11_fold_cost <fixture.jsonl> [reps]');
    Halt(2);
  end;
  Reps := 1;
  if ParamCount >= 2 then
    Reps := StrToIntDef(ParamStr(2), 1);
  WriteLn('PROBE fold-cost fixture=', ParamStr(1), ' reps=', Reps,
    ' nproc_loadavg=', ReadFileText('/proc/loadavg'));
  for I := 1 to Reps do
    RunOnce(ParamStr(1), I);
  WriteLn('PROBE done');
end.
