program f_torn_tail_diag;
{**
 * F torn-tail 诊断探针（只读会话；临时 home 自建自清）。
 *
 * 复现 `F torn-tail scan vs load divergence` 的构造（WAL 尾行截断 8 字节 +
 * 不以换行结尾），逐阶段打印**实测**：盘上字节数、LoadSession 结果、
 * ForkPreview 的 Err、以及第二次装载的形态。用于定位「装愈合→二次装载」
 * 之间的口径漂移。
 *
 * 使用： build/bin/f_torn_tail_diag
 *}

{$mode objfpc}{$H+}
{$modeswitch advancedrecords}

uses
  {$ifdef unix}
  nextpas.core.thread.init,
  {$endif}
  nextpas.core.base,
  nextpas.core.text.conv,
  nextpas.core.text.view,
  nextpas.core.fs,
  code888.protocol.types,
  code888.protocol,
  code888.session,
  code888.session.core,
  code888.session.export;

var
  Home, WKey, EvPath, Good, Torn, Raw: string;
  S: TSession;
  P: TForkPreview;
  R: TSessionScanResult;
  Lines: TStringArray;
  I: Integer;

function FileSizeOf(const APath: string): Int64;
var
  F: IFile;
begin
  F := Open(APath, [fmRead]);
  Result := F.Size;
  F := nil;
end;

procedure Dump(const ATag: string; const AText: string);
var
  V, L: TStringView;
  N: Integer;
begin
  V := TStringView.FromStr(AText);
  N := 0;
  while ViewSplitLine(V, L) do
  begin
    Inc(N);
    WriteLn('  LINE ', N, ' len=', L.Len, ' head60=[', L.Left(60).ToString, ']');
  end;
  if V.Len > 0 then
  begin
    Inc(N);
    WriteLn('  LINE ', N, ' len=', V.Len, ' TAIL-noNL head60=[', V.Left(60).ToString, ']');
  end;
  WriteLn('  ', ATag, ': lines=', N, ' bytes=', Length(AText));
end;

begin
  Home := 'build/probe-ftorndiag';
  RemoveAll(Home);
  MkdirAll(Home);
  WKey := EncodeWorkspaceKey('/ws/ftorn');
  S := CreatePersistedSession(Home, '/ws/ftorn', 'ft1');
  S.RecordMessage(MakeTextMessage('m1', mrUser, 'alpha'), 'test');
  S.RecordMessage(MakeTextMessage('m2', mrUser, 'beta'), 'test');
  EvPath := PathJoin2(S.PersistDir, 'events.jsonl');
  Good := ReadFileText(EvPath);
  S.Free;

  WriteLn('--- GOOD ---');
  Dump('good', Good);

  Lines := SplitSessionLines(Good);
  Torn := '';
  for I := 0 to High(Lines) - 2 do
    Torn := Torn + Lines[I] + #10;
  Torn := Torn + Copy(Lines[High(Lines) - 1], 1,
    Length(Lines[High(Lines) - 1]) - 8);
  WriteFileText(EvPath, Torn);

  WriteLn('--- TORN on disk: bytes=', FileSizeOf(EvPath), ' ---');
  Dump('torn', Torn);

  WriteLn('--- LOAD #1 ---');
  try
    S := LoadSession(Home, WKey, 'ft1');
    WriteLn('  load1 ok messages=', S.MessageCount,
      ' events=', S.SnapshotOf('probe').EventCount,
      ' stats_lines=', S.LoadStats.EventLinesParsed,
      ' disk_now=', FileSizeOf(EvPath));
    S.Free;
    WriteLn('  after Free disk bytes=', FileSizeOf(EvPath));
  except
    on E: ECore do
      WriteLn('  load1 RAISED ', E.ClassName, ': ', E.Message);
  end;
  WriteLn('  post-load1 disk bytes=', FileSizeOf(EvPath));
  Raw := ReadFileText(EvPath);
  WriteLn('  post-load1 text bytes=', Length(Raw), ' tail40=[',
    Copy(Raw, Length(Raw) - 39, 40), ']');
  Dump('healed', Raw);

  WriteLn('--- LOAD #2 (fresh instance) ---');
  try
    S := LoadSession(Home, WKey, 'ft1');
    WriteLn('  load2 ok messages=', S.MessageCount,
      ' events=', S.SnapshotOf('probe').EventCount,
      ' stats_lines=', S.LoadStats.EventLinesParsed,
      ' stats_reads=', S.LoadStats.EventFileReads);
    S.Free;
  except
    on E: ECore do
      WriteLn('  load2 RAISED ', E.ClassName, ': ', E.Message);
  end;

  WriteLn('--- FORK PREVIEW ---');
  if ForkPreview(Home, 'ft1', 'm2', P) then
    WriteLn('  preview TRUE found=', P.Found, ' keep=', P.Keep, ' total=', P.Total)
  else
    WriteLn('  preview FALSE found=', P.Found, ' err=[', P.Err, ']');

  WriteLn('--- SESSION EVENT SCAN (shipped) ---');
  Lines := SplitSessionLines(ReadFileText(EvPath));
  R := SessionEventScanLines(Lines, 'm2', True);
  WriteLn('  scan keep=', R.Keep, ' total=', R.Total, ' outcome=', Ord(R.Outcome),
    ' errline=', R.ErrLine, ' err=[', R.Err, ']');

  RemoveAll(Home);
  WriteLn('PROBE done');
end.
