program t11_fold_diag;
{ T-11 折叠诊断：夹具 → TryEventFromView → FoldSessionEvents（临时探针）。 }
{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

uses
  nextpas.core.base,
  nextpas.core.fs,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  code888.protocol.types,
  code888.protocol.codec,
  code888.session.pure;

var
  Lines: TStringArray;
  Evs: array of TEvent;
  LineNos: array of Integer;
  Msgs: TMessageList;
  St: TFoldState;
  Outc: TSessionFoldOutcome;
  I, N: Integer;
  E: TEvent;
  Err: string;
begin
  Lines := ReadFileLines(ParamStr(1));
  N := Length(Lines);
  SetLength(Evs, N);
  SetLength(LineNos, N);
  for I := 0 to N - 1 do
  begin
    if not TryEventFromView(TStringView.FromStr(Lines[I]), E, Err) then
    begin
      WriteLn('EVFAIL line=', I + 1, ' err=[', Err, ']');
      Halt(1);
    end;
    Evs[I] := E;
    LineNos[I] := I + 1;
  end;
  St := Default(TFoldState);
  SetLength(Msgs, 0);
  if not FoldSessionEvents(Evs, LineNos, Msgs, St, Outc) then
    WriteLn('FOLDFAIL line=', Outc.LineNo, ' err=[', Outc.Err, ']')
  else
    WriteLn('FOLDOK msgs=', Outc.MessageCount, ' parses=', Outc.PayloadParses,
      ' markers=', Outc.Markers, ' life=', Ord(Outc.Life));
end.
