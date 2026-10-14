{ W2 MCP minimal loop bench placeholder (W2-T8): Loopback mix, compiles,
  no threshold change. Uses core channels via wire leaf only (no second
  line protocol). Shape-only iters line, THR table untouched. }
program bench_mcp_wire;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.thread.init,
  nextpas.core.base,
  nextpas.core.time,
  nextpas.core.text.conv,
  code888.tools.mcp.store,
  code888.tools.mcp.wire;

var
  S: TMcpStore;
  D: TMcpServerDef;
  Tools: TStringArray;
  ResJson, Err: string;
  I, Rounds: Integer;
  V: Int64;
  T0, T1: QWord;
  Ok: Boolean;

begin
  Rounds := 2000;
  if (ParamCount >= 1) and TryStrToInt64(ParamStr(1), V) and (V > 0) then
    Rounds := Integer(V);
  S := CreateMcpStore;
  try
    D.Name := 'bench';
    D.Command := 'loopback:bench';
    D.Url := '';
    D.State := mssAlive;
    D.Disabled := False;
    S.RegisterServer(D);
    S.InitBegin('bench');
    S.InitAddHandshake('bench', 'ep');
    S.InitFinish('bench');
    S.InitComplete('bench');
    Ok := McpWireConnect(S, 'bench', 'loopback:bench', 30000, nil, Err);
    if not Ok then
    begin
      WriteLn('mcp-wire.loopback-mix: connect failed: ' + Err);
      Halt(1);
    end;
    T0 := QWord(GetTickCount64);
    for I := 1 to Rounds do
    begin
      if not McpWireListTools(S, 'bench', 30000, 0, nil, Tools, Err) then
      begin
        WriteLn('mcp-wire.loopback-mix: list failed: ' + Err);
        Halt(1);
      end;
      if not McpWireCallTool(S, 'bench', 't', '{}', 30000, 0, nil,
        ResJson, Err) then
      begin
        if ResJson = 'unreachable' then
          WriteLn('unreachable');
      end;
      McpWireClose('bench');
      McpWireConnect(S, 'bench', 'loopback:bench', 30000, nil, Err);
    end;
    T1 := QWord(GetTickCount64);
    WriteLn('mcp-wire.loopback-mix: iters=' + IntToStr(Rounds) +
      ' elapsed_ms=' + IntToStr(Int64(T1 - T0)));
  finally
    McpWireClose('bench');
    FreeMcpStore(S);
  end;
end.
