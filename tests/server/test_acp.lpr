program test_acp;

{$I nextpas.core.settings.inc}

uses
  nextpas.core.base,
  nextpas.core.test,
  nextpas.core.json,
  nextpas.core.json.value,
  nextpas.core.json.types,
  code888.acp.protocol;

var
  T: TTestSuite;

type
  TFakeHost = class(TInterfacedObject, IAcpHost)
  private
    FCancelled: string;
  public
    function NewSession(const ACwd: string; out AId, AErr: string): Boolean;
    function LoadSession(const AId, ACwd: string; out AErr: string): Boolean;
    function Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
      out AStopReason, AErr: string): Boolean;
    procedure Cancel(const AId: string);
    property Cancelled: string read FCancelled;
  end;

var
  GCaptured: TStringArray;

procedure CaptureLine(const ALine: string);
begin
  SetLength(GCaptured, Length(GCaptured) + 1);
  GCaptured[High(GCaptured)] := ALine;
end;

procedure ResetCapture;
begin
  GCaptured := nil;
end;

function TFakeHost.NewSession(const ACwd: string; out AId, AErr: string): Boolean;
begin
  AErr := '';
  AId := 'sess-1';
  Result := True;
end;

function TFakeHost.LoadSession(const AId, ACwd: string; out AErr: string): Boolean;
begin
  AErr := '';
  Result := AId = 'sess-1';
  if not Result then
    AErr := 'unknown session: ' + AId;
end;

function TFakeHost.Prompt(const AId, AText: string; const AEmit: TAcpUpdateSink;
  out AStopReason, AErr: string): Boolean;
begin
  AErr := '';
  AStopReason := 'end_turn';
  Result := AId = 'sess-1';
  if not Result then
  begin
    AErr := 'unknown session: ' + AId;
    Exit;
  end;
  if Assigned(AEmit) then
    AEmit('hello ' + AText);
end;

procedure TFakeHost.Cancel(const AId: string);
begin
  FCancelled := AId;
end;

function LastJson: IJsonDocument;
begin
  Result := JsonParse(GCaptured[High(GCaptured)]);
end;

procedure TestInitializeGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
  Root, Caps: TJsonValue;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    CheckTrue(S.HandleLine('{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}'),
      'initialize handled');
    CheckEqual(1, Length(GCaptured), 'one initialize frame');
    Doc := LastJson;
    CheckTrue(not Doc.HasError, 'initialize json');
    Root := Doc.Root;
    CheckEqual(Int64(1), Root.ObjectGet('result').ObjectGet('protocolVersion').AsInt,
      'protocol version');
    Caps := Root.ObjectGet('result').ObjectGet('agentCapabilities');
    CheckTrue(Caps.ObjectGet('loadSession').AsBool, 'loadSession capability');
    CheckTrue(Root.ObjectGet('result').ObjectGet('authMethods').IsArray,
      'authMethods array');
  finally
    S.Free;
  end;
end;

procedure TestSessionNewGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp","mcpServers":[]}}');
    Doc := LastJson;
    CheckTrue(not Doc.HasError, 'new json');
    CheckEqual('sess-1', Doc.Root.ObjectGet('result').ObjectGet('sessionId').AsStr.ToString,
      'session id');
  finally
    S.Free;
  end;
end;

procedure TestPromptGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"jsonrpc":"2.0","id":3,"method":"session/prompt","params":' +
      '{"sessionId":"sess-1","prompt":[{"type":"text","text":"world"}]}}');
    CheckEqual(2, Length(GCaptured), 'update then result');
    Doc := JsonParse(GCaptured[0]);
    CheckTrue(not Doc.HasError, 'update json');
    CheckEqual('session/update', Doc.Root.ObjectGet('method').AsStr.ToString,
      'update method');
    CheckEqual('hello world',
      Doc.Root.ObjectGet('params').ObjectGet('update').ObjectGet('content').ObjectGet('text').AsStr.ToString,
      'update text');
    Doc := JsonParse(GCaptured[1]);
    CheckEqual('end_turn',
      Doc.Root.ObjectGet('result').ObjectGet('stopReason').AsStr.ToString,
      'stop reason');
  finally
    S.Free;
  end;
end;

procedure TestCancelNotification;
var
  H: TFakeHost;
  S: TAcpServer;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{"jsonrpc":"2.0","method":"session/cancel","params":{"sessionId":"sess-1"}}');
    CheckEqual('sess-1', H.Cancelled, 'host cancel');
    CheckEqual(0, Length(GCaptured), 'cancel has no response');
  finally
    S.Free;
  end;
end;

procedure TestErrorsGolden;
var
  H: TFakeHost;
  S: TAcpServer;
  Doc: IJsonDocument;
begin
  ResetCapture;
  H := TFakeHost.Create;
  S := TAcpServer.Create(H, @CaptureLine);
  try
    S.HandleLine('{not json');
    Doc := LastJson;
    CheckEqual(Int64(-32700), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'parse error');
    S.HandleLine('{"jsonrpc":"2.0","id":4,"method":"no/such"}');
    Doc := LastJson;
    CheckEqual(Int64(-32601), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'method not found');
    S.HandleLine('{"jsonrpc":"2.0","id":5,"method":"session/prompt",' +
      '"params":{"sessionId":"sess-1","prompt":[]}}');
    Doc := LastJson;
    CheckEqual(Int64(-32602), Doc.Root.ObjectGet('error').ObjectGet('code').AsInt,
      'missing prompt text');
  finally
    S.Free;
  end;
end;

begin
  T := TTestSuite.Create('code888.acp.protocol');
  T.Test('initialize golden', @TestInitializeGolden);
  T.Test('session/new golden', @TestSessionNewGolden);
  T.Test('prompt golden', @TestPromptGolden);
  T.Test('cancel notification', @TestCancelNotification);
  T.Test('errors golden', @TestErrorsGolden);
  if not T.Run then
    Halt(1);
end.
