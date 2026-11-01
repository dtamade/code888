program test_mermaid_worker;

{ P2-162 — mermaid 真 worker 子进程链门测：
  协议编解码 / 真子进程渲染 / 单飞 / 超帽拒绝 / 超时组杀 / 输出帽。
  子进程走自重入（build/bin/code888 --mermaid-render-child）；测试钩子
  --hang-ms / --flood 只由本门测传入。 }

{$I nextpas.core.settings.inc}

uses
  nextpas.core.test,
  nextpas.core.base,
  nextpas.core.process,
  nextpas.core.process.base,
  nextpas.core.time,
  nextpas.core.time.base,
  nextpas.core.text.conv,
  nextpas.core.tui.ansi.parse,
  code888.tui.mermaid,
  code888.tui.mermaid.model,
  code888.tui.mermaid.worker,
  code888.tui.scrollback.types,
  code888.tui.scrollback.mermaid;

var
  T: TTestSuite;

function Dupe(const S: string; N: Integer): string;
var
  I: Integer;
begin
  Result := '';
  for I := 1 to N do
    Result := Result + S;
end;

function PumpUntil(AWorker: TMermaidWorker; ATimeoutMs: Integer): Boolean;
var
  LWaited: Integer;
begin
  LWaited := 0;
  while LWaited < ATimeoutMs do
  begin
    AWorker.Pump(LWaited);
    if not AWorker.HasPending then
      Exit(True);
    TSleep.ForDuration(TDuration.FromMilliseconds(5));
    Inc(LWaited, 5);
  end;
  Result := False;
end;

procedure TestFacadePlaceholder;
var
  W: TMermaidWorker;
  Blk: TScrollbackBlock;
  LKeys: array of string;
  Src: string;
  I, LN: Integer;
  LFound: Boolean;
begin
  { 61 条有效行 → 估计超行帽 → 走 worker（不需要真超 64KiB）。 }
  Src := 'graph TD'#10;
  for I := 1 to 61 do
    Src := Src + '  N' + IntToStr(I) + ' --> N' + IntToStr(I + 1) + #10;
  Blk := Default(TScrollbackBlock);
  LN := 0;
  System.SetLength(Blk.RawLines, 64);
  Blk.RawLines[LN].Chars := '```mermaid';
  Inc(LN);
  for I := 1 to 62 do
  begin
    Blk.RawLines[LN].Chars := '  N' + IntToStr(I) + ' --> N' + IntToStr(I + 1);
    Inc(LN);
  end;
  Blk.RawLines[LN].Chars := '```';
  Inc(LN);
  System.SetLength(Blk.RawLines, LN);
  Blk.Lines := Blk.RawLines;
  LKeys := nil;
  W := TMermaidWorker.Create;
  try
    CheckTrue(ApplyMermaidFences(Blk, False, LKeys, W),
      'facade offload rewrote block');
    CheckTrue(W.HasPending, 'facade enqueued worker');
    LFound := False;
    for I := 0 to System.Length(Blk.Lines) - 1 do
      if Pos('渲染中', Blk.Lines[I].Chars) > 0 then
        LFound := True;
    CheckTrue(LFound, 'facade placeholder visible');
    CheckTrue(PumpUntil(W, 15000), 'facade worker finished');
    CheckTrue(ApplyMermaidFences(Blk, False, LKeys, W),
      'facade reprojected block');
    LFound := False;
    for I := 0 to System.Length(Blk.Lines) - 1 do
      if Pos('渲染中', Blk.Lines[I].Chars) > 0 then
        LFound := True;
    CheckFalse(LFound, 'facade placeholder gone');
  finally
    W.Free;
  end;
end;

procedure TestCodecRoundTrip;
var
  LArt, LOut: TMermaidArt;
  LW: string;
begin
  LArt := Default(TMermaidArt);
  LArt.OK := True;
  LArt.TooWide := False;
  System.SetLength(LArt.Rows, 3);
  LArt.Rows[0] := '┌───┐';
  LArt.Rows[1] := '│ 中 文 │  ';
  LArt.Rows[2] := '';
  System.SetLength(LArt.NodeHits, 2);
  LArt.NodeHits[0].Row := 1;
  LArt.NodeHits[0].ColFrom := 2;
  LArt.NodeHits[0].ColTo := 8;
  LArt.NodeHits[0].NodeIdx := 0;
  LArt.NodeHits[0].Caption := 'Node A with spaces';
  LArt.NodeHits[1].Row := 2;
  LArt.NodeHits[1].ColFrom := 0;
  LArt.NodeHits[1].ColTo := 1;
  LArt.NodeHits[1].NodeIdx := 1;
  LArt.NodeHits[1].Caption := '';

  LW := MermaidWorkerEncode(LArt, 65536);
  CheckTrue(LW <> '', 'codec encode non-empty');
  CheckTrue(MermaidWorkerDecode(LW, LOut), 'codec decode ok');
  CheckTrue(LOut.OK, 'codec ok flag');
  CheckFalse(LOut.TooWide, 'codec toowide flag');
  CheckEqual(3, System.Length(LOut.Rows), 'codec rows count');
  CheckEqual('┌───┐', LOut.Rows[0], 'codec row 0');
  CheckEqual('│ 中 文 │  ', LOut.Rows[1], 'codec row 1 keeps trailing spaces');
  CheckEqual('', LOut.Rows[2], 'codec empty row preserved');
  CheckEqual(2, System.Length(LOut.NodeHits), 'codec hits count');
  CheckEqual(1, LOut.NodeHits[0].Row, 'codec hit row');
  CheckEqual(2, LOut.NodeHits[0].ColFrom, 'codec hit colfrom');
  CheckEqual(8, LOut.NodeHits[0].ColTo, 'codec hit colto');
  CheckEqual('Node A with spaces', LOut.NodeHits[0].Caption,
    'codec hit caption spaces');
end;

procedure TestCodecRejects;
var
  LArt, LOut: TMermaidArt;
  LW: string;
begin
  LArt := Default(TMermaidArt);
  CheckFalse(MermaidWorkerDecode('garbage', LOut), 'codec rejects garbage');
  CheckFalse(MermaidWorkerDecode('', LOut), 'codec rejects empty');
  LArt.OK := True;
  System.SetLength(LArt.Rows, 2);
  LArt.Rows[0] := Dupe('x', 200);
  LArt.Rows[1] := Dupe('y', 200);
  LW := MermaidWorkerEncode(LArt, 64);
  CheckEqual('', LW, 'codec over cap returns empty');
  CheckFalse(MermaidWorkerDecode(LW, LOut), 'codec empty decode false');
end;

procedure TestRealSubprocess;
var
  W: TMermaidWorker;
  LArt, LRef: TMermaidArt;
  LOutcome: TMermaidWorkerOutcome;
  Src: string;
  I: Integer;
begin
  Src := 'graph TD'#10'  A --> B'#10;
  W := TMermaidWorker.Create;
  try
    CheckFalse(W.Lookup(Src, LArt, LOutcome), 'worker cold cache');
    CheckTrue(W.Request(Src, 200, 60), 'worker spawn accepted');
    CheckTrue(PumpUntil(W, 10000), 'worker child finished');
    CheckTrue(W.Lookup(Src, LArt, LOutcome), 'worker result cached');
    CheckTrue(LOutcome = mwoOk, 'worker outcome ok');
    LRef := TuiMermaidRender(Src);
    CheckEqual(System.Length(LRef.Rows), System.Length(LArt.Rows),
      'worker rows match in-process');
    for I := 0 to System.Length(LRef.Rows) - 1 do
      CheckEqual(LRef.Rows[I], LArt.Rows[I], 'worker row ' + IntToStr(I));
    CheckEqual(System.Length(LRef.NodeHits), System.Length(LArt.NodeHits),
      'worker hits match in-process');
  finally
    W.Free;
  end;
end;

procedure TestSingleFlight;
var
  W: TMermaidWorker;
  LArt: TMermaidArt;
  LOutcome: TMermaidWorkerOutcome;
  Src: string;
begin
  Src := 'graph LR'#10'  X --> Y'#10;
  W := TMermaidWorker.Create;
  try
    CheckTrue(W.Request(Src, 200, 60), 'single-flight first request spawns');
    CheckFalse(W.Request(Src, 200, 60), 'single-flight second request no spawn');
    CheckEqual(Int64(1), W.SpawnCount, 'single-flight spawn count 1');
    CheckTrue(PumpUntil(W, 10000), 'single-flight finished');
    CheckFalse(W.Request(Src, 200, 60), 'single-flight cached no spawn');
    CheckEqual(Int64(1), W.SpawnCount, 'single-flight cached spawn count stays 1');
    CheckTrue(W.Lookup(Src, LArt, LOutcome), 'single-flight cached result');
  finally
    W.Free;
  end;
end;

procedure TestRefusedOverCap;
var
  W: TMermaidWorker;
  LArt: TMermaidArt;
  LOutcome: TMermaidWorkerOutcome;
  Src: string;
begin
  Src := Dupe('x', 64 * 1024 + 1);
  W := TMermaidWorker.Create;
  try
    CheckFalse(W.Request(Src, 200, 60), 'over-cap request refused');
    CheckEqual(Int64(0), W.SpawnCount, 'over-cap no spawn');
    CheckTrue(W.Lookup(Src, LArt, LOutcome), 'over-cap negative cache');
    CheckTrue(LOutcome = mwoRefused, 'over-cap outcome refused');
  finally
    W.Free;
  end;
end;

procedure TestTimeoutGroupKill;
var
  W: TMermaidWorker;
  LArt: TMermaidArt;
  LOutcome: TMermaidWorkerOutcome;
begin
  W := TMermaidWorker.CreateWithArgs(MermaidWorkerExe, ['--hang-ms', '5000'], 200);
  try
    CheckTrue(W.Request('graph TD'#10'  A --> B'#10, 200, 60),
      'timeout request spawns');
    CheckTrue(PumpUntil(W, 4000), 'timeout child reaped within bound');
    CheckTrue(W.Lookup('graph TD'#10'  A --> B'#10, LArt, LOutcome),
      'timeout negative cache');
    CheckTrue(LOutcome = mwoFailed, 'timeout outcome failed');
  finally
    W.Free;
  end;
end;

procedure TestOutputCap;
var
  W: TMermaidWorker;
  LArt: TMermaidArt;
  LOutcome: TMermaidWorkerOutcome;
  Src: string;
begin
  Src := 'graph TD'#10'  A --> B'#10;
  W := TMermaidWorker.CreateWithArgs(MermaidWorkerExe, ['--flood'], 5000);
  try
    CheckTrue(W.Request(Src, 200, 60), 'flood request spawns');
    CheckTrue(PumpUntil(W, 6000), 'flood child reaped');
    CheckTrue(W.Lookup(Src, LArt, LOutcome), 'flood negative cache');
    CheckTrue(LOutcome = mwoFailed, 'flood outcome failed');
  finally
    W.Free;
  end;
end;

begin
  T := TTestSuite.Create('mermaid worker (P2-162)');
  T.Test('codec round-trip', @TestCodecRoundTrip);
  T.Test('codec rejects', @TestCodecRejects);
  T.Test('facade placeholder', @TestFacadePlaceholder);
  T.Test('real subprocess render', @TestRealSubprocess);
  T.Test('single-flight', @TestSingleFlight);
  T.Test('over-cap refused', @TestRefusedOverCap);
  T.Test('timeout group kill', @TestTimeoutGroupKill);
  T.Test('output cap', @TestOutputCap);
  if not T.Run then
    Halt(1);
end.
